import Foundation
import LightspeedCore

/// Everything the engine searches: the merged items from all sources plus the app's MRU list.
///
/// An immutable value. Building one folds every title and precomputes a recency order, so make a
/// new Snapshot when a source publishes, not per keystroke. Item IDs should be unique; if two items
/// share an ID, the first one is kept.
public struct Snapshot: Sendable {
    public var items: [Item] { index.items }
    /// Most recent first. `mru.first` is the item the user is on now.
    public var mru: [ItemID] { index.mru }

    let index: SnapshotIndex

    public init(items: [Item], mru: [ItemID] = []) {
        index = SnapshotIndex(items: items, mru: mru)
    }

    public static let empty = Snapshot(items: [])
}

/// Per-item data the matcher reads on every keystroke.
struct PreparedItem: Sendable {
    /// The folded title.
    let title: [UInt32]
    let wordStart: [Bool]
    /// Folded words from keywords, subtitle, URL host and status ("running", "waiting").
    let secondaryWords: [[UInt32]]
    /// URL without scheme, "www." or trailing slashes ("github.com/acme/api"), as text and folded.
    let urlKeyText: String
    let urlKey: [UInt32]
    /// The host part of `urlKeyText` ("github.com").
    let hostKeyText: Substring
    /// Character mask of everything searchable.
    let mask: UInt64

    init(_ item: Item) {
        title = Fold.scalars(item.title)
        wordStart = Fold.wordStarts(title)
        var secondary: [[UInt32]] = []
        for k in item.keywords { secondary += Fold.words(Fold.scalars(k)) }
        if let s = item.subtitle { secondary += Fold.words(Fold.scalars(s)) }
        if let host = item.url?.host() { secondary += Fold.words(Fold.scalars(host)) }
        switch item.status {
        case .running: secondary.append(Fold.scalars("running"))
        case .waiting: secondary.append(Fold.scalars("waiting"))
        case .idle, nil: break
        }
        secondaryWords = secondary
        urlKeyText = item.url.map { URLText.key($0.absoluteString) } ?? ""
        urlKey = Fold.scalars(urlKeyText)
        hostKeyText = URLText.host(ofKey: urlKeyText)
        var m = Fold.mask(title) | Fold.mask(urlKey)
        for w in secondary { m |= Fold.mask(w) }
        mask = m
    }
}

/// The immutable, shared body of a Snapshot.
final class SnapshotIndex: Sendable {
    let items: [Item]
    let mru: [ItemID]
    let prepared: [PreparedItem]
    /// Position in `mru`, or nil.
    let mruPosition: [Int?]
    /// rank[i] is item i's place in the recency order (0 = most recent). A permutation of 0..<count.
    let rank: [Int]
    /// Item indices in recency order: byRank[rank[i]] == i.
    let byRank: [Int]
    /// The item the user is on now (the first MRU entry present in the snapshot).
    let current: Int?

    init(items rawItems: [Item], mru: [ItemID]) {
        var seen = Set<ItemID>()
        let items = rawItems.filter { seen.insert($0.id).inserted }
        self.items = items
        self.mru = mru
        prepared = items.map(PreparedItem.init)

        var mruIndex: [ItemID: Int] = [:]
        for (pos, id) in mru.enumerated() where mruIndex[id] == nil { mruIndex[id] = pos }
        let mruPosition = items.map { mruIndex[$0.id] }
        self.mruPosition = mruPosition

        // Recency order: MRU position, then lastUsed (newest first), then open before closed,
        // then folded title, then title, then id. Total, so ties never depend on input order.
        let prepared = self.prepared
        let order = items.indices.sorted { a, b in
            let ia = items[a], ib = items[b]
            switch (mruPosition[a], mruPosition[b]) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            switch (ia.lastUsed, ib.lastUsed) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if ia.isOpen != ib.isOpen { return ia.isOpen }
            if prepared[a].title != prepared[b].title {
                return prepared[a].title.lexicographicallyPrecedes(prepared[b].title)
            }
            if ia.title != ib.title { return ia.title < ib.title }
            if ia.id.source != ib.id.source { return ia.id.source.rawValue < ib.id.source.rawValue }
            return ia.id.key < ib.id.key
        }
        byRank = order
        var rank = [Int](repeating: 0, count: items.count)
        for (r, i) in order.enumerated() { rank[i] = r }
        self.rank = rank

        var indexOfID: [ItemID: Int] = [:]
        for (i, item) in items.enumerated() { indexOfID[item.id] = i }
        current = mru.lazy.compactMap { indexOfID[$0] }.first
    }
}
