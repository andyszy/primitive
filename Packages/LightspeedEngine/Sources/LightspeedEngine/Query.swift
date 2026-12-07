import Foundation
import LightspeedCore

/// How the panel was summoned. Chrome modes change verbs, ordering and which items are offered.
public enum SummonMode: Hashable, Sendable {
    /// The global hotkey (Cmd-Space style).
    case global
    /// Summoned over Chrome's address bar (Cmd-L). `currentURL` is the tab the user is on.
    case chromeAddressBar(currentURL: URL?)
    /// Summoned for a new Chrome tab (Cmd-T).
    case chromeNewTab

    var isChrome: Bool {
        if case .global = self { return false }
        return true
    }
}

/// The scope chips. `.all` shows everything the mode allows.
public enum Scope: Hashable, Sendable, CaseIterable {
    case all
    /// Chrome tabs (`ItemKind.tab`).
    case tabs
    /// AI sessions (`ItemKind.session`): Claude, ChatGPT, Copilot. Shown as "Sessions".
    case claude
    case windows
    case apps
    /// History, bookmarks and synthetic web rows.
    case web
    /// Sessions, windows and pages of the app the panel was summoned over (`Query.appBundleID`).
    /// Empty when the query names no app.
    case thisApp

    /// True when an item of `kind` can belong to this scope. For `.thisApp` the item's
    /// `bundleID` must also match `Query.appBundleID`.
    public func contains(_ kind: ItemKind) -> Bool {
        switch self {
        case .all: true
        case .tabs: kind == .tab
        case .claude: kind == .session
        case .windows: kind == .window
        case .apps: kind == .app
        case .web: kind == .history || kind == .bookmark || kind == .web
        case .thisApp: kind == .window || kind == .tab || kind == .session
        }
    }
}

/// One keystroke's worth of input. `now` is passed in; the engine never reads a clock.
public struct Query: Hashable, Sendable {
    public var text: String
    public var scope: Scope
    public var mode: SummonMode
    public var now: Date
    /// Most item rows returned (synthetic rows such as "Ask Claude" are extra).
    public var maxRows: Int
    /// The app the panel was summoned over, for the `.thisApp` scope.
    public var appBundleID: String?
    /// What the user picked before for this exact text (from `PickMemory.scores`).
    public var learned: LearnedScores

    public static let defaultMaxRows = 50
    /// With an empty query, items used within this window count as "recently used".
    public static let recentWindow: TimeInterval = 24 * 60 * 60

    public init(
        text: String,
        scope: Scope = .all,
        mode: SummonMode = .global,
        now: Date,
        maxRows: Int = Query.defaultMaxRows,
        appBundleID: String? = nil,
        learned: LearnedScores = .none
    ) {
        self.appBundleID = appBundleID
        self.learned = learned
        self.text = text
        self.scope = scope
        self.mode = mode
        self.now = now
        self.maxRows = max(0, maxRows)
    }
}
