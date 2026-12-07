import Foundation
import LightspeedCore
import LightspeedEngine

/// Where web pages open: Google Chrome (the default) or Lightspeed's own built-in browser.
public enum BrowserEngine: String, Sendable, CaseIterable {
    case chrome
    case lightspeed

    public static let defaultsKey = "browser.engine"

    /// Anything other than "lightspeed" (including nothing) means Chrome. The built-in browser
    /// is experimental and only on in developer builds: with `builtInAllowed` false it is
    /// always Chrome, whatever is stored.
    public init(defaultsValue: String?, builtInAllowed: Bool = true) {
        self = builtInAllowed && defaultsValue == BrowserEngine.lightspeed.rawValue ? .lightspeed : .chrome
    }
}

/// The source id of Lightspeed's own pages.
extension SourceID {
    public static let browser: SourceID = "browser"
}

/// Where the panel was summoned from, as far as routing cares.
public enum PageOrigin: Sendable, Equatable {
    /// ⌘Space, or ⌘L / ⌘T in Chrome.
    case elsewhere
    /// ⌘L / ⌘T in one of Lightspeed's own page windows (its page id).
    case lightspeedPage(String)

    public var pageID: String? { if case .lightspeedPage(let id) = self { id } else { nil } }
}

/// Where an http(s) URL chosen in the panel goes.
public enum URLRoute: Sendable, Equatable {
    /// Load it in that Lightspeed page (⌘L from a page, ↵ on Go / Reload).
    case lightspeedNavigate(pageID: String)
    /// A new Lightspeed page window.
    case lightspeedNewPage
    /// Chrome's current tab (⌘L from Chrome).
    case chromeCurrentTab
    /// A new Chrome tab.
    case chromeNewTab
    /// NSWorkspace: the default handler (non-web URLs, or no Chrome).
    case system

    public var opensInLightspeed: Bool {
        switch self {
        case .lightspeedNavigate, .lightspeedNewPage: true
        default: false
        }
    }

    public var opensInChrome: Bool { self == .chromeCurrentTab || self == .chromeNewTab }
}

public enum BrowserRouting {
    static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    /// Whether ↵ / ⌘↵ means "this page" rather than "a new one".
    public static func inCurrent(verb: Verb, key: ActKey, mode: SummonMode) -> Bool {
        guard key == .primary, case .chromeAddressBar = mode else { return false }
        return verb == .goInCurrentTab || verb == .reload
    }

    /// The routing decision for a URL row.
    ///
    /// - Non-web URLs (claude://, mailto:, file:) always go to the system.
    /// - From a Lightspeed page, ⌘L ↵ loads that page and anything else opens a new page,
    ///   whatever the engine (it is our own window).
    /// - Engine `lightspeed`: a new Lightspeed page, except ⌘L ↵ from Chrome, which still loads
    ///   Chrome's current tab (the user asked for that tab).
    /// - Engine `chrome`: exactly as before (Chrome when it is there and either connected or
    ///   summoned from Chrome; otherwise the default browser).
    public static func route(
        _ url: URL, verb: Verb, key: ActKey, mode: SummonMode, engine: BrowserEngine, origin: PageOrigin,
        chromeAvailable: Bool, chromeConnected: Bool
    ) -> URLRoute {
        let current = inCurrent(verb: verb, key: key, mode: mode)
        // Reload / Go on a local page shown in Lightspeed stays in that page.
        if let page = origin.pageID, current, url.isFileURL { return .lightspeedNavigate(pageID: page) }
        guard isWeb(url) else { return .system }
        if let page = origin.pageID {
            return current ? .lightspeedNavigate(pageID: page) : .lightspeedNewPage
        }
        switch engine {
        case .lightspeed:
            return current && chromeAvailable ? .chromeCurrentTab : .lightspeedNewPage
        case .chrome:
            guard chromeAvailable, mode != .global || chromeConnected else { return .system }
            return current ? .chromeCurrentTab : .chromeNewTab
        }
    }

    /// History and bookmark rows normally ask Chrome to open them (`.activate`), and the "Open
    /// <url>" row hands its URL to the system. When the URL is going to Lightspeed instead, open
    /// the URL directly (ChromeIntegration.open then routes it to a Lightspeed page).
    public static func adjust(_ plan: ActionPlan, item: Item, engine: BrowserEngine, origin: PageOrigin) -> ActionPlan {
        guard engine == .lightspeed || origin.pageID != nil,
            item.kind == .history || item.kind == .bookmark || item.kind == .web,
            plan == .perform(.activate) || plan == .perform(.openStandalone),
            let url = item.url, isWeb(url)
        else { return plan }
        return .openURL(url)
    }

    /// Rewrites the synthetic "Open …" and "Search Google" rows so they name where they go.
    public static func relabel(_ rows: [ResultRow], mode: SummonMode, engine: BrowserEngine, origin: PageOrigin) -> [ResultRow] {
        let fromPage = origin.pageID != nil
        guard fromPage || engine == .lightspeed else { return rows }
        return rows.map { row in
            guard row.item.id.source == .web, ["open", "google", "reload"].contains(row.item.id.key) else { return row }
            var r = row
            if row.item.id.key == "reload" {
                if fromPage { r.item.title = "Reload this page" }
                return r
            }
            let isOpen = row.item.id.key == "open"
            switch mode {
            case .global:
                if isOpen { r.item.subtitle = "in Lightspeed" }
            case .chromeAddressBar:
                // From Chrome the current tab is still Chrome's; from a page it is the page.
                if fromPage { r.item.subtitle = "in this page" }
            case .chromeNewTab:
                if isOpen {
                    if r.item.title.hasSuffix(" in new tab") {
                        r.item.title = String(r.item.title.dropLast(" in new tab".count)) + " in a new page"
                    }
                    r.item.subtitle = "new Lightspeed page"
                } else {
                    r.item.subtitle = "in a new Lightspeed page"
                }
            }
            return r
        }
    }
}

/// One page to reopen at launch.
public struct SavedPage: Codable, Sendable, Equatable {
    public var url: String
    /// NSStringFromRect form; nil uses the remembered default.
    public var frame: String?

    public init(url: String, frame: String? = nil) {
        self.url = url
        self.frame = frame
    }

    /// Pages worth reopening: http(s) and file URLs only (no about:blank, no data:).
    public static func restorable(_ pages: [SavedPage]) -> [SavedPage] {
        pages.filter { p in
            guard let u = URL(string: p.url), let s = u.scheme?.lowercased() else { return false }
            return s == "http" || s == "https" || s == "file"
        }
    }
}
