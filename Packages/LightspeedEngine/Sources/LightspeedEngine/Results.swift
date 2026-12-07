import Foundation
import LightspeedCore

/// How well a row matched. Cases are declared worst to best, so `a > b` means "a is the better match".
public enum MatchTier: Int, Comparable, Sendable, CaseIterable, CustomStringConvertible {
    /// The query's letters appear in order in the title, with a minimum quality bar.
    case fuzzy = 1
    /// The query appears contiguously somewhere in the title.
    case substring
    /// A keyword, subtitle word, host word or status word starts with the query (or the URL does).
    case keyword
    /// The query is the initials of words in the title ("lld" for "Lightspeed launcher design").
    case acronym
    /// A word in the title (not the first) starts with the query.
    case wordPrefix
    /// The title starts with the query.
    case titlePrefix

    public static func < (a: MatchTier, b: MatchTier) -> Bool { a.rawValue < b.rawValue }

    public var description: String {
        switch self {
        case .fuzzy: "fuzzy"
        case .substring: "substring"
        case .keyword: "keyword"
        case .acronym: "acronym"
        case .wordPrefix: "wordPrefix"
        case .titlePrefix: "titlePrefix"
        }
    }
}

/// What pressing Enter on a row does.
public enum Verb: Hashable, Sendable {
    /// Bring an open tab, window or running app to the front.
    case switchTo
    /// Open a Claude session.
    case resume
    /// Launch an app, or open a page in Chrome (global mode).
    case open
    /// Load a page in the current Chrome tab (address-bar mode).
    case goInCurrentTab
    /// Load a page in a new Chrome tab (new-tab mode).
    case openInNewTab
    /// The typed URL is already open: switch to that tab instead of opening a duplicate.
    case switchToOpenTab
    case searchGoogle
    case askClaude
    /// Reload the current tab (address-bar mode, text untouched).
    case reload
}

public struct ResultRow: Hashable, Sendable {
    public var item: Item
    /// The match tier, or nil for recents (empty query) and synthetic rows.
    public var tier: MatchTier?
    /// Ranges of `item.title` to highlight, sorted and non-overlapping.
    public var titleMatchRanges: [Range<String.Index>]
    public var verb: Verb

    public init(item: Item, tier: MatchTier?, titleMatchRanges: [Range<String.Index>], verb: Verb) {
        self.item = item
        self.tier = tier
        self.titleMatchRanges = titleMatchRanges
        self.verb = verb
    }
}

public struct Results: Hashable, Sendable {
    public var rows: [ResultRow]
    /// For each scope, how many item rows that scope would show for the current text
    /// (ignoring the active scope and the row cap; synthetic rows are not counted).
    public var counts: [Scope: Int]
    /// The row Enter acts on. 0 when `rows` is empty.
    public var selectedIndex: Int

    public init(rows: [ResultRow], counts: [Scope: Int], selectedIndex: Int) {
        self.rows = rows
        self.counts = counts
        self.selectedIndex = selectedIndex
    }

    public var selectedRow: ResultRow? { rows.indices.contains(selectedIndex) ? rows[selectedIndex] : nil }
}
