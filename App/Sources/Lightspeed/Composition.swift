import AppKit
import ClaudeSource
import LightspeedCore
import LightspeedEngine
import SystemSources

// MARK: - Composition root
//
// The one place where the app picks its sources. The engine is LightspeedEngine's pure
// `search(_:in:)`, called by LauncherViewModel on every keystroke against
// `SourceRegistry.snapshot`.
enum Composition {
    /// The windows source, kept so the UI can ask whether it needs Accessibility.
    nonisolated(unsafe) static var windowsSource: WindowsSource?

    static func makeSources(demo: Bool) -> [any Source] {
        if demo { return [DemoSource()] }
        let windows = WindowsSource()
        windowsSource = windows
        return [
            ClaudeSource(),  // .standard config
            AppsSource(),
            windows,
            // >>> ChromeSource goes here when Packages/ChromeSource lands:
            //       1. add `.package(path: "../Packages/ChromeSource")` and its product in App/Package.swift
            //       2. `import ChromeSource` above and add `ChromeSource()` to this list
            //     Its tab/history/bookmark items then flow through the same registry and engine.
        ]
    }
}

// MARK: - App-side vocabulary on top of the engine's types

extension Scope: @retroactive Identifiable {
    public var id: Int { Scope.allCases.firstIndex(of: self) ?? 0 }

    /// Chip order is the engine's case order; ⌘1–⌘6 index into it.
    static func at(_ index: Int) -> Scope? { allCases.indices.contains(index) ? allCases[index] : nil }

    var title: String {
        switch self {
        case .all: "All"
        case .tabs: "Tabs"
        case .claude: "Claude"
        case .windows: "Windows"
        case .apps: "Apps"
        case .web: "Web"
        }
    }
}

extension SummonMode {
    var isAddressBar: Bool { if case .chromeAddressBar = self { true } else { false } }
    /// Same mode ignoring the address-bar URL (for "same hotkey again toggles off").
    func sameKind(as other: SummonMode) -> Bool {
        switch (self, other) {
        case (.global, .global), (.chromeNewTab, .chromeNewTab), (.chromeAddressBar, .chromeAddressBar): true
        default: false
        }
    }
}

extension ResultRow: @retroactive Identifiable {
    public var id: String { item.id.description }

    /// Highlight ranges as Character offsets into the title.
    var titleOffsets: [Range<Int>] {
        let t = item.title
        return titleMatchRanges.map {
            t.distance(from: t.startIndex, to: $0.lowerBound)..<t.distance(from: t.startIndex, to: $0.upperBound)
        }
    }

    var isSynthetic: Bool { item.kind == .web && item.id.source == .web }
}

// MARK: - SourceRegistry

/// Owns the sources: starts them, keeps each one's latest items, rebuilds ONE engine Snapshot
/// off the main actor whenever a source publishes (or the MRU changes), and swaps it in
/// atomically on the main actor. Keeps the MRU of ItemIDs and routes actions to the owning source.
@MainActor
final class SourceRegistry {
    private let sources: [SourceID: any Source]
    private let order: [SourceID]
    private var latest: [SourceID: [Item]] = [:]
    private var tasks: [Task<Void, Never>] = []
    private var activationObserver: NSObjectProtocol?

    private var mru: [ItemID] = []
    private static let mruKey = "mru.v1"
    private static let mruLimit = 500

    private var rebuilding = false
    private var rebuildAgain = false

    /// The current engine snapshot. Replaced as a whole, never mutated.
    private(set) var snapshot = Snapshot.empty
    private(set) var hasTabs = false
    private(set) var hasSessions = false
    private(set) var waitingCount = 0
    /// Time the last Snapshot build took, off-main.
    private(set) var lastBuildMillis: Double = 0
    private(set) var buildCount = 0

    /// Called on the main actor after each new snapshot is swapped in.
    var onChange: (() -> Void)?

    init(sources: [any Source]) {
        var map: [SourceID: any Source] = [:]
        var order: [SourceID] = []
        for s in sources where map[s.id] == nil {
            map[s.id] = s
            order.append(s.id)
        }
        self.sources = map
        self.order = order
        loadMRU()
    }

    func itemCounts() -> [(SourceID, Int?)] { order.map { ($0, latest[$0]?.count) } }
    var allSourcesPublished: Bool { order.allSatisfy { latest[$0] != nil } }

    func start() {
        for id in order {
            guard let source = sources[id] else { continue }
            let stream = source.snapshots
            tasks.append(Task { [weak self] in
                for await items in stream { self?.apply(items, from: id) }
            })
            Task.detached { await source.start() }
        }
        // App switches made outside Lightspeed still count as "recently used".
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.appActivated(bundleID: bid) }
        }
        Log.notice("registry started \(order.count) source(s): \(order.map(\.rawValue).joined(separator: ", "))")
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        for source in sources.values { Task.detached { await source.stop() } }
    }

    func supportedActions(for item: Item) -> [ActionKind] {
        sources[item.id.source]?.supportedActions(for: item) ?? []
    }

    func perform(_ action: ActionKind, on item: Item) async throws {
        if !(item.kind == .web && item.id.source == .web) { bump(item.id) }
        if let source = sources[item.id.source] {
            try await source.perform(action, on: item)
        } else if let url = item.url {
            NSWorkspace.shared.open(url)
        } else {
            throw SourceError.itemNotFound(item.id)
        }
    }

    /// For the bundle id of the app an item lives in, used to hand activation over.
    func bump(_ id: ItemID) {
        mru.removeAll { $0 == id }
        mru.insert(id, at: 0)
        if mru.count > Self.mruLimit { mru.removeLast(mru.count - Self.mruLimit) }
        if let data = try? JSONEncoder().encode(mru) { UserDefaults.standard.set(data, forKey: Self.mruKey) }
        scheduleRebuild()
    }

    // MARK: private

    private func appActivated(bundleID: String?) {
        guard let bundleID, bundleID != Bundle.main.bundleIdentifier else { return }
        guard let app = latest[.apps]?.first(where: { $0.bundleID == bundleID }) else { return }
        if mru.first != app.id { bump(app.id) }
    }

    private func apply(_ items: [Item], from id: SourceID) {
        latest[id] = items
        if id == .windows || id == .apps {
            IconLoader.shared.prefetch(items.prefix(200).map(\.icon))
        }
        scheduleRebuild()
    }

    /// Coalesces bursts: at most one build in flight, plus one more if anything changed meanwhile.
    private func scheduleRebuild() {
        if rebuilding {
            rebuildAgain = true
            return
        }
        rebuilding = true
        let items = order.flatMap { latest[$0] ?? [] }
        let mru = self.mru
        Task.detached(priority: .userInitiated) {
            let t0 = CFAbsoluteTimeGetCurrent()
            let snap = Snapshot(items: items, mru: mru)
            var tabs = false, sessions = false, waiting = 0
            for it in items {
                if it.kind == .tab { tabs = true }
                if it.kind == .session {
                    sessions = true
                    if it.status == .waiting { waiting += 1 }
                }
            }
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let (hasTabs, hasSessions, waitingCount) = (tabs, sessions, waiting)
            await MainActor.run {
                self.snapshot = snap
                self.hasTabs = hasTabs
                self.hasSessions = hasSessions
                self.waitingCount = waitingCount
                self.lastBuildMillis = ms
                self.buildCount += 1
                self.rebuilding = false
                self.onChange?()
                if self.rebuildAgain {
                    self.rebuildAgain = false
                    self.scheduleRebuild()
                }
            }
        }
    }

    private func loadMRU() {
        if let data = UserDefaults.standard.data(forKey: Self.mruKey),
            let ids = try? JSONDecoder().decode([ItemID].self, from: data)
        {
            mru = ids
        }
    }
}
