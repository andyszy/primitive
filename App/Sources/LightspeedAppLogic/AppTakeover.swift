import Foundation
import LightspeedCore
import LightspeedEngine

/// What the panel was summoned for, on top of the engine's SummonMode. App-level presentation:
/// a scope preset and extra synthetic rows; the engine itself is unchanged.
public enum PanelPreset: Sendable, Equatable {
    /// ⌘Space, or a Chrome mode (those are engine SummonModes).
    case none
    /// ⇧⌘A in Claude: Claude's own sessions (this-app scope), current first, the previous one selected.
    case claudeSwitch
    /// ⇧⌘A in Chrome (in place of Chrome's Search Tabs): the Tabs scope.
    case tabs
    /// ⇧⌘A in any other app: the "this app" scope (that app's windows).
    case thisApp
    /// ⌘T in Claude: "New Claude session: …" first. `folder` is the frontmost session's project,
    /// only when we know which session is frontmost.
    case claudeNewSession(folder: String?)

    public var isClaude: Bool {
        switch self {
        case .claudeSwitch, .claudeNewSession: true
        case .none, .tabs, .thisApp: false
        }
    }
    /// The scope chip the panel opens on.
    public var scope: Scope {
        switch self {
        case .claudeSwitch: .thisApp
        case .tabs: .tabs
        case .thisApp: .thisApp
        case .none, .claudeNewSession: .all
        }
    }
    public var isNewSession: Bool { if case .claudeNewSession = self { true } else { false } }
}

/// The apps whose ⌘L / ⌘T / ⇧⌘A Lightspeed takes over while they are frontmost. With the
/// every-app switch on (the default) that is every app but Lightspeed; otherwise only the listed
/// apps, each behind its own switch.
public struct TakeoverApp: Sendable, Equatable {
    /// `plain`: apps whose own ⌘L / ⌘T are expendable (⌘T only makes tabs nobody needs);
    /// both keys just open the panel, as ⌘Space does.
    public enum Kind: Sendable, Equatable { case chrome, claude, plain }
    public let bundleID: String
    public let name: String
    public let kind: Kind
    public let defaultOn: Bool
    public var defaultsKey: String { "takeover.\(bundleID)" }
    public var menuTitle: String { "Take over ⌘L / ⌘T / ⇧⌘A in \(name)" }

    /// `takeover.everywhere`: take the keys over in every app (on by default).
    public static let everywhereKey = "takeover.everywhere"
    public static let everywhereTitle = "Take over ⌘L / ⌘T / ⇧⌘A in Every App"
    /// Never taken over: Lightspeed's own page windows handle ⌘L / ⌘T themselves.
    public static let ownBundleID = "dev.lightspeed.app"

    /// The app whose keys to take over, given the frontmost app and the switches.
    public static func resolve(
        bundleID: String?, name: String?, everywhere: Bool, isEnabled: (TakeoverApp) -> Bool
    ) -> TakeoverApp? {
        guard let bundleID, bundleID != ownBundleID else { return nil }
        if let listed = app(for: bundleID) { return everywhere || isEnabled(listed) ? listed : nil }
        guard everywhere else { return nil }
        return TakeoverApp(bundleID: bundleID, name: name ?? bundleID, kind: .plain, defaultOn: true)
    }

    public static let chrome = TakeoverApp(bundleID: "com.google.Chrome", name: "Chrome", kind: .chrome, defaultOn: false)
    public static let claude = TakeoverApp(bundleID: "com.anthropic.claudefordesktop", name: "Claude", kind: .claude, defaultOn: true)
    public static let finder = TakeoverApp(bundleID: "com.apple.finder", name: "Finder", kind: .plain, defaultOn: true)
    public static let terminal = TakeoverApp(bundleID: "com.apple.Terminal", name: "Terminal", kind: .plain, defaultOn: true)
    public static let all: [TakeoverApp] = [.chrome, .claude, .finder, .terminal]

    public static func app(for bundleID: String?) -> TakeoverApp? { all.first { $0.bundleID == bundleID } }
}

public enum ClaudeModes {
    public static let newSessionKey = "claude-new"

    /// claude://code/new, with ?q= for text and &folder= for a known project folder.
    public static func newSessionURL(text: String, folder: String?) -> URL {
        var parts: [String] = []
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { parts.append("q=" + encode(t)) }
        if let folder, !folder.isEmpty { parts.append("folder=" + encode(folder)) }
        return URL(string: "claude://code/new" + (parts.isEmpty ? "" : "?" + parts.joined(separator: "&")))!
    }

    public static func askURL(text: String) -> URL {
        URL(string: "claude://claude.ai/new?q=" + encode(text.trimmingCharacters(in: .whitespacesAndNewlines)))!
    }

    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// ⌘T rows: "New Claude session: <text>" then "Ask Claude: <text>" then the engine's own
    /// matches (its Ask row dropped, since it is now second). Empty text: one blank new session.
    public static func newSessionResults(_ engine: Results, text: String, folder: String?) -> Results {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = Item(
            id: ItemID(source: .web, key: newSessionKey), kind: .web,
            title: t.isEmpty ? "New Claude session" : "New Claude session: \(t)",
            subtitle: folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Claude Code",
            url: newSessionURL(text: t, folder: folder), icon: .symbol("plus"))
        var rows = [ResultRow(item: new, tier: nil, titleMatchRanges: [], verb: .askClaude)]
        if t.isEmpty {
            return Results(rows: rows, counts: engine.counts, selectedIndex: 0)
        }
        let ask = Item(
            id: ItemID(source: .web, key: "ask"), kind: .web, title: "Ask Claude: \(t)", subtitle: "new chat",
            url: askURL(text: t), icon: .symbol("sparkle"))
        rows.append(ResultRow(item: ask, tier: nil, titleMatchRanges: [], verb: .askClaude))
        rows += engine.rows.filter { !($0.item.id.source == .web && $0.item.id.key == "ask") }
        return Results(rows: rows, counts: engine.counts, selectedIndex: 0)
    }

    /// The session in front in Claude: the one whose title is the frontmost Claude window's
    /// title (`exact`), else the most recently active one (not exact).
    public static func currentSession(windowTitle: String?, sessions: [Item]) -> (item: Item, exact: Bool)? {
        if let w = windowTitle?.trimmingCharacters(in: .whitespaces), !w.isEmpty {
            let hits = sessions.filter { $0.title == w }
            if hits.count == 1 { return (hits[0], true) }
        }
        guard let recent = sessions.max(by: { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }) else { return nil }
        return (recent, false)
    }

    /// A session's project folder, from its subtitle (`~/code/x` → `/Users/me/code/x`).
    public static func folder(of session: Item) -> String? {
        guard let s = session.subtitle, s.hasPrefix("/") || s.hasPrefix("~") else { return nil }
        return (s as NSString).expandingTildeInPath
    }
}
