import AppKit
import LightspeedCore

// MARK: - Composition root
//
// This is the ONE place where the app picks its search engine and its sources.
// Everything else in the app talks to `any SearchEngine` and `SourceRegistry` only.
//
// To plug in the real packages when they land:
//   1. Add them to App/Package.swift:
//        .package(path: "../Packages/LightspeedEngine"),
//        .package(path: "../Packages/ClaudeSource"),
//        .package(path: "../Packages/SystemSources"),
//      and list their products in the Lightspeed target's dependencies.
//   2. In `makeSources()`, return the real sources instead of `DemoSource()`, e.g.
//        [ClaudeSource(), ChromeTabsSource(), WindowsSource(), AppsSource()]
//   3. In `makeEngine()`, return an adapter that wraps LightspeedEngine and maps its
//      result type onto `SearchResult` / `ResultRow` below (write the adapter in this file).
//   4. Delete PlaceholderEngine.swift and DemoSource.swift.
enum Composition {
    static func makeSources() -> [any Source] {
        // >>> Plug real sources in here. <<<
        [DemoSource()]
    }

    static func makeEngine() -> any SearchEngine {
        // >>> Plug the real engine (via an adapter) in here. <<<
        PlaceholderEngine()
    }
}

// MARK: - Shared vocabulary between the UI and the engine

/// How the panel was summoned. The engine may rank differently per mode
/// (from Chrome, web rows go ahead of apps).
enum SummonMode: String, Sendable {
    /// ⌘Space (or the fallback hotkey) anywhere.
    case global
    /// ⌘L while Chrome is frontmost (only with the `chromeTakeover` default on).
    case chromeAddressBar
    /// ⌘T while Chrome is frontmost (only with the `chromeTakeover` default on).
    case chromeNewTab
}

/// The count chips under the search field. Order here is the chip order and the ⌘1–⌘6 order.
enum Scope: Int, CaseIterable, Sendable, Hashable, Identifiable {
    case all, tabs, claude, windows, apps, web
    var id: Int { rawValue }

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

    /// Which chip an item kind counts toward.
    static func of(_ kind: ItemKind) -> Scope {
        switch kind {
        case .tab: .tabs
        case .session: .claude
        case .window: .windows
        case .app: .apps
        case .history, .bookmark, .web: .web
        }
    }

    func contains(_ kind: ItemKind) -> Bool { self == .all || Scope.of(kind) == self }
}

/// Everything the engine needs to rank: the merged items plus the app's own MRU.
struct CatalogSnapshot: Sendable {
    var items: [Item]
    /// 0 = most recently acted on through Lightspeed. Items never acted on are absent.
    var mruRank: [ItemID: Int]

    static let empty = CatalogSnapshot(items: [], mruRank: [:])
}

/// One row as the UI draws it.
struct ResultRow: Identifiable, Hashable, Sendable {
    /// Stable across searches so selection and scrolling survive re-ranking.
    var id: String { item.id.description }
    var item: Item
    /// Character offsets into `item.title` to draw as matched.
    var titleHighlights: [Range<Int>] = []
    /// True for rows the engine made up ("Search Google for …", "Ask Claude …", "Open <url>").
    var isSynthetic: Bool = false
}

struct SearchResult: Sendable {
    var rows: [ResultRow]
    /// Count per chip for the current text, ignoring the current scope. `.all` is the total.
    var counts: [Scope: Int]
    var selectedIndex: Int
    /// Optional small header over the list ("Recent", "Tabs").
    var sectionTitle: String?

    static let empty = SearchResult(rows: [], counts: [:], selectedIndex: 0, sectionTitle: nil)
}

/// The engine seam. Must be fast enough to call on every keystroke on the main thread.
protocol SearchEngine: Sendable {
    func search(text: String, scope: Scope, mode: SummonMode, snapshot: CatalogSnapshot, now: Date)
        -> SearchResult
}

// MARK: - SourceRegistry

/// Owns the sources: starts them, keeps each one's latest snapshot, merges them into one
/// array, keeps an MRU of ItemIDs, and routes actions back to the source that owns an item.
@MainActor
final class SourceRegistry {
    private let sources: [SourceID: any Source]
    private let order: [SourceID]
    private var latest: [SourceID: [Item]] = [:]
    private var tasks: [Task<Void, Never>] = []

    private var mru: [ItemID] = []
    private var mruRank: [ItemID: Int] = [:]
    private static let mruKey = "mru.v1"
    private static let mruLimit = 500

    /// Called on the main actor whenever any source publishes a new snapshot.
    var onChange: (() -> Void)?

    private(set) var snapshot = CatalogSnapshot.empty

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

    func start() {
        for id in order {
            guard let source = sources[id] else { continue }
            let stream = source.snapshots
            tasks.append(Task { [weak self] in
                for await items in stream {
                    self?.apply(items, from: id)
                }
            })
            Task.detached { await source.start() }
        }
        Log.notice("registry started \(order.count) source(s): \(order.map(\.rawValue).joined(separator: ", "))")
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        for source in sources.values {
            Task.detached { await source.stop() }
        }
    }

    func supportedActions(for item: Item) -> [ActionKind] {
        if let s = sources[item.id.source] { return s.supportedActions(for: item) }
        return item.url != nil ? [.activate, .openStandalone] : [.activate]
    }

    /// Bumps the MRU (for real items) and hands the action to the owning source.
    /// Engine-made web rows with no owning source open their URL in the default browser.
    func perform(_ action: ActionKind, on item: Item) async throws {
        if item.kind != .web { bump(item.id) }
        if let source = sources[item.id.source] {
            try await source.perform(action, on: item)
        } else if let url = item.url {
            NSWorkspace.shared.open(url)
        } else {
            throw SourceError.itemNotFound(item.id)
        }
    }

    // MARK: private

    private func apply(_ items: [Item], from id: SourceID) {
        latest[id] = items
        rebuild()
        onChange?()
    }

    private func rebuild() {
        snapshot = CatalogSnapshot(items: order.flatMap { latest[$0] ?? [] }, mruRank: mruRank)
    }

    private func bump(_ id: ItemID) {
        mru.removeAll { $0 == id }
        mru.insert(id, at: 0)
        if mru.count > Self.mruLimit { mru.removeLast(mru.count - Self.mruLimit) }
        reindexMRU()
        rebuild()
        if let data = try? JSONEncoder().encode(mru) {
            UserDefaults.standard.set(data, forKey: Self.mruKey)
        }
    }

    private func loadMRU() {
        if let data = UserDefaults.standard.data(forKey: Self.mruKey),
            let ids = try? JSONDecoder().decode([ItemID].self, from: data)
        {
            mru = ids
        }
        reindexMRU()
    }

    private func reindexMRU() {
        mruRank = Dictionary(uniqueKeysWithValues: mru.enumerated().map { ($1, $0) })
    }
}
