import AppKit
import ChromeSource
import ClaudeSource
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import SystemSources
import AgentAppSources
import ScriptedSources

// MARK: - Composition root
//
// The one place where the app picks its sources. The engine is LightspeedEngine's pure
// `search(_:in:)`, called by LauncherViewModel on every keystroke against
// `SourceRegistry.snapshot`.
enum Composition {
    /// The windows source, kept so the UI can ask whether it needs Accessibility.
    nonisolated(unsafe) static var windowsSource: WindowsSource?
    /// The Chrome source, kept for summon modes, tab routing, favicons and the menu status.
    nonisolated(unsafe) static var chromeSource: ChromeSource?

    @MainActor static func makeSources(demo: Bool) -> [any Source] {
        if demo { return [DemoSource()] }
        let windows = WindowsSource()
        windowsSource = windows
        let chrome = ChromeSource()
        chrome.onProfileChange { change, p in
            Log.notice("chrome helper \(change == .connected ? "connected" : "disconnected"): profile \(p.label), version \(p.extensionVersion ?? "unknown")")
        }
        chromeSource = chrome
        return [
            ClaudeSource(),  // .standard config
        ] + AgentAppSources.all()  // ChatGPT and Copilot sessions; VS Code, Cursor, Zed, Obsidian, Notion
            + ScriptedSources.all()  // Safari, Terminal, iTerm2, Ghostty tabs and Apple Notes (AppleScript)
            + [
            AppsSource(),
            windows,
            chrome,  // tabs, history, bookmarks (extension), AppleScript tabs as a fallback
            Browser.shared.source,  // Lightspeed's own pages, in both engine modes
        ]
    }
}

// MARK: - App-side vocabulary on top of the engine's types

extension Scope: @retroactive Identifiable {
    public var id: Int { Scope.allCases.firstIndex(of: self) ?? 0 }

    /// Chip order is the engine's case order; ⌘1–⌘7 index into it (⌘7: this app, when shown).
    static func at(_ index: Int) -> Scope? { allCases.indices.contains(index) ? allCases[index] : nil }

    var title: String {
        switch self {
        case .all: "All"
        case .tabs: "Tabs"
        case .claude: "Sessions"
        case .windows: "Windows"
        case .apps: "Apps"
        case .web: "Web"
        case .thisApp: "This App"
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
    /// Apps with tab rows (Chrome, Arc, Safari, Terminal…): their window rows are redundant.
    private(set) var tabApps: Set<String> = []
    var hasTabs: Bool { !tabApps.isEmpty }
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

    /// Re-reads the sources that can't watch their apps (AppleScript ones), one after another so
    /// first-run Automation prompts come one at a time. Never awaited by the show.
    func refreshOnShow() {
        let refreshable = order.compactMap { sources[$0] as? any ShowRefreshable }
        guard !refreshable.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            for s in refreshable { await s.refreshOnShow() }
        }
    }

    func supportedActions(for item: Item) -> [ActionKind] {
        sources[item.id.source]?.supportedActions(for: item) ?? []
    }

    /// ⌘⌫. No MRU bump: the item is going away.
    func close(_ item: Item) async throws {
        guard let source = sources[item.id.source] else { throw SourceError.unsupported(.close) }
        try await source.perform(.close, on: item)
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

    // MARK: where the user is now

    private var lastFocused: (id: ItemID, date: Date)?

    /// WindowsSource stamps `lastUsed = now` on the focused window whenever an app activates or
    /// its focused window changes, so the newest window in a publish is the focused one. Bump it
    /// into the MRU so ⌘Space, ↵ flips back to the previous window from the first use.
    private func trackFocusedWindow(_ items: [Item]) {
        guard let top = items.max(by: { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }),
            let date = top.lastUsed
        else { return }
        if let last = lastFocused, last.id == top.id || date <= last.date { return }
        // Focus that passed through another window of the same app moments ago (an app
        // activating and then opening or raising a different window) is a transient: drop it
        // from the front so it doesn't take the flip-back slot from the place you came from.
        if let last = lastFocused, mru.first == last.id, date.timeIntervalSince(last.date) < 1.0,
            last.id.key.split(separator: ":").first == top.id.key.split(separator: ":").first
        {
            mru.removeFirst()
        }
        lastFocused = (top.id, date)
        if mru.first != top.id { bump(top.id) }
    }

    /// The item the user is on now: the frontmost app's focused window if we have it,
    /// else that app's item. Nil when Lightspeed itself is frontmost or nothing matches.
    func currentItemID() -> ItemID? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        if front.bundleIdentifier == Bundle.main.bundleIdentifier {
            // One of Lightspeed's own pages, when it is the key window.
            return Browser.shared.keyPage?.itemID
        }
        let prefix = "\(front.processIdentifier):"
        if let w = latest[.windows]?.filter({ $0.id.key.hasPrefix(prefix) })
            .max(by: { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) })
        {
            return w.id
        }
        guard let bid = front.bundleIdentifier else { return nil }
        return latest[.apps]?.first(where: { $0.bundleID == bid })?.id
    }

    /// For a show: the snapshot whose MRU starts with where the user is now. Bumps nothing.
    /// Usually the live MRU already starts there (focus tracking), and this returns nil; when it
    /// doesn't (a switch in the last ~100 ms), it builds a one-off Snapshot (~1-2 ms).
    ///
    /// When "now" is a window, the app's own row is dropped from the front of the MRU: choosing
    /// an app row bumps it, and it would otherwise take the flip-back slot (⌘Space ↵ would
    /// "switch" to the app you are already in instead of returning to the previous place).
    func presentationSnapshot() -> Snapshot? {
        guard let cur = currentItemID() else { return nil }
        let mru = snapshot.mru
        var redundant: ItemID?
        if cur.source == .windows, let bid = latest[.windows]?.first(where: { $0.id == cur })?.bundleID,
            let appID = latest[.apps]?.first(where: { $0.bundleID == bid })?.id,
            mru.prefix(3).contains(appID)
        {
            redundant = appID
        }
        guard mru.first != cur || redundant != nil else { return nil }
        return Snapshot(items: snapshot.items, mru: [cur] + mru.filter { $0 != cur && $0 != redundant })
    }

    /// Called as the user acts from the panel: the place they are leaving is the last place
    /// they used, even if focus never changed while Lightspeed was watching (e.g. the window
    /// that was already focused at launch). Without this it may not be in the MRU at all.
    func noteLeavingCurrent() {
        guard let cur = currentItemID(), mru.first != cur else { return }
        bump(cur)
    }

    func items(of id: SourceID) -> [Item] { latest[id] ?? [] }

    /// The Claude session in front: matched by the frontmost Claude window's title (exact), else
    /// the most recently active session (not exact).
    func currentClaudeSession() -> (item: Item, exact: Bool)? {
        let claude = TakeoverApp.claude.bundleID
        let title = latest[.windows]?.filter { $0.bundleID == claude }
            .max(by: { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) })?.title
        let sessions = (latest[.claude] ?? []).filter { $0.kind == .session }
        return ClaudeModes.currentSession(windowTitle: title, sessions: sessions)
    }

    /// ⌘L in Claude: the MRU with the current session first, so the engine puts it on row 0
    /// and selects the previous session. Bumps nothing.
    func claudeSwitchSnapshot() -> Snapshot? {
        guard let cur = currentClaudeSession()?.item.id else { return nil }
        return Snapshot(items: snapshot.items, mru: [cur] + snapshot.mru.filter { $0 != cur })
    }

    /// ⌘T in Claude: the project folder, only when we know which session is in front.
    func newSessionFolder() -> String? {
        guard let (item, exact) = currentClaudeSession(), exact else { return nil }
        return ClaudeModes.folder(of: item)
    }

    // MARK: private

    private func appActivated(bundleID: String?) {
        guard let bundleID, bundleID != Bundle.main.bundleIdentifier else { return }
        guard let app = latest[.apps]?.first(where: { $0.bundleID == bundleID }) else { return }
        // When we know the app's windows, focus tracking bumps the focused window instead; an
        // app row bumped as well would take the flip-back slot from the previous window.
        if latest[.windows]?.contains(where: { $0.bundleID == bundleID }) == true { return }
        if mru.first != app.id { bump(app.id) }
    }

    private func apply(_ items: [Item], from id: SourceID) {
        latest[id] = items
        if id == .windows { trackFocusedWindow(items) }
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
        let raw = order.flatMap { latest[$0] ?? [] }
        let mru = self.mru
        Task.detached(priority: .userInitiated) {
            let t0 = CFAbsoluteTimeGetCurrent()
            let items = OpenDocuments.merge(raw)  // an open editor folder becomes its window row
            let snap = Snapshot(items: items, mru: mru)
            var tabs = Set<String>(), sessions = false, waiting = 0
            for it in items {
                // Apps with tab rows (not Lightspeed's own pages): their window rows are redundant.
                if it.kind == .tab, it.id.source != .browser, let b = it.bundleID { tabs.insert(b) }
                if it.kind == .session, it.id.source == .claude {
                    sessions = true
                    if it.status == .waiting { waiting += 1 }
                }
            }
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let (tabApps, hasSessions, waitingCount) = (tabs, sessions, waiting)
            await MainActor.run {
                self.snapshot = snap
                self.tabApps = tabApps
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
