import Foundation
import LightspeedCore

/// Turns Chrome state into Lightspeed items.
///
/// Item keys:
/// - open tab (extension):   "<profileInstanceId>:<tabId>"
/// - open tab (AppleScript): "as:<windowId>:<tabIndex>" (tab index 1-based, as AppleScript counts)
/// - history:                "h:<url>"
/// - bookmark:               "b:<url>"
public enum ChromeItemMapper {
    public static let bundleID = "com.google.Chrome"
    public static let historyCap = 3000

    /// `profileColors`: 0xRRGGBB by browser bundle id, then Google account (lowercased), from
    /// each browser's Local State.
    public static func items(
        from state: ChromeState, appleScriptTabs: [AppleScriptTab] = [], profileColors: [String: [String: UInt32]] = [:]
    ) -> [Item] {
        let connected = state.connectedProfiles
        var items: [Item] = []
        var openURLs = Set<String>()
        if connected.isEmpty {
            for t in appleScriptTabs {
                items.append(item(for: t))
                openURLs.insert(t.url)
            }
        } else {
            let perBrowser = Dictionary(grouping: connected, by: \.browser).mapValues(\.count)
            for p in connected {
                guard let snap = p.tabs else { continue }
                let badge = badge(for: p, connectedProfiles: connected.count, inBrowser: perBrowser[p.browser] ?? 1)
                for t in snap.tabs {
                    var it = item(for: t, profile: p, badge: badge)
                    if badge != nil, let e = p.email?.lowercased() { it.badgeColor = profileColors[p.browser]?[e] }
                    items.append(it)
                    openURLs.insert(t.url)
                }
            }
        }
        items += historyItems(state: state, excluding: openURLs)
        items += bookmarkItems(state: state)
        return items
    }

    /// Google Chrome tabs show the profile's label when several profiles are connected. Tabs of
    /// another browser always say which browser, plus the profile when it has several.
    static func badge(for p: ChromeProfileState, connectedProfiles: Int, inBrowser: Int) -> String? {
        guard let other = ChromiumBrowsers.browser(bundleID: p.browserBundleID), other != ChromiumBrowsers.chrome else {
            return connectedProfiles > 1 ? p.label : nil
        }
        return inBrowser > 1 ? "\(other.name) · \(p.label)" : other.name
    }

    public static func item(for t: ChromeTab, profile: ChromeProfileState, badge: String?) -> Item {
        let url = URL(string: t.url)
        var keywords: [String] = []
        if t.pinned { keywords.append("pinned") }
        if t.audible { keywords.append("audible") }
        if t.incognito { keywords.append("incognito") }
        // The profile's label (its Google account, unless the user named it) is searchable
        // when it is shown, so "gmail tradewinds" finds that profile's Gmail.
        if let badge { keywords.append(badge) }
        if let name = ChromiumBrowsers.browser(bundleID: profile.browserBundleID)?.name { keywords.append(name.lowercased()) }
        return Item(
            id: ItemID(source: .chrome, key: "\(profile.id):\(t.tabId)"),
            kind: .tab,
            title: t.title.isEmpty ? t.url : t.title,
            subtitle: url?.host(),
            detail: t.url,
            keywords: keywords,
            badge: badge,
            url: url,
            lastUsed: t.lastAccessed.map { Date(timeIntervalSince1970: $0 / 1000) },
            isOpen: true,
            icon: url.map { .favicon(pageURL: $0) } ?? .bundleID(profile.browser),
            bundleID: profile.browser
        )
    }

    public static func item(for t: AppleScriptTab) -> Item {
        let url = URL(string: t.url)
        return Item(
            id: ItemID(source: .chrome, key: "as:\(t.windowId):\(t.index)"),
            kind: .tab,
            title: t.title.isEmpty ? t.url : t.title,
            subtitle: url?.host(),
            detail: t.url,
            keywords: t.isActive ? ["active"] : [],
            url: url,
            isOpen: true,
            icon: url.map { .favicon(pageURL: $0) } ?? .bundleID(bundleID),
            bundleID: bundleID
        )
    }

    /// History from every profile, one row per URL (newest visit wins), newest first, without
    /// URLs that are open in a tab, at most `historyCap`.
    public static func historyItems(state: ChromeState, excluding openURLs: Set<String>) -> [Item] {
        var best: [String: (entry: ChromeHistoryEntry, browser: String)] = [:]
        for p in state.profiles.values {
            for h in p.history where !openURLs.contains(h.url) {
                if let have = best[h.url], (have.entry.lastVisitTime ?? 0) >= (h.lastVisitTime ?? 0) { continue }
                best[h.url] = (h, p.browser)
            }
        }
        let sorted = best.values.sorted {
            (($0.entry.lastVisitTime ?? 0), $1.entry.url) > (($1.entry.lastVisitTime ?? 0), $0.entry.url)
        }
        return sorted.prefix(historyCap).compactMap { pair in
            let h = pair.entry
            guard let url = URL(string: h.url) else { return nil }
            return Item(
                id: ItemID(source: .chrome, key: "h:\(h.url)"),
                kind: .history,
                title: h.title.isEmpty ? h.url : h.title,
                subtitle: url.host(),
                detail: h.url,
                url: url,
                lastUsed: h.lastVisitTime.map { Date(timeIntervalSince1970: $0 / 1000) },
                isOpen: false,
                icon: .favicon(pageURL: url),
                bundleID: pair.browser
            )
        }
    }

    /// Bookmarks from every profile, one row per URL, in profile then tree order.
    public static func bookmarkItems(state: ChromeState) -> [Item] {
        var seen = Set<String>()
        var out: [Item] = []
        for p in state.profiles.values.sorted(by: { $0.id < $1.id }) {
            for b in p.bookmarks where seen.insert(b.url).inserted {
                guard let url = URL(string: b.url) else { continue }
                out.append(
                    Item(
                        id: ItemID(source: .chrome, key: "b:\(b.url)"),
                        kind: .bookmark,
                        title: b.title.isEmpty ? b.url : b.title,
                        subtitle: url.host(),
                        detail: b.url,
                        url: url,
                        isOpen: false,
                        icon: .favicon(pageURL: url),
                        bundleID: p.browser
                    ))
            }
        }
        return out
    }

    // MARK: Keys back to tabs

    enum TabRef: Equatable {
        case extensionTab(profile: String, tabId: Int)
        case appleScript(windowId: Int, index: Int)
        case history(url: String)
        case bookmark(url: String)
    }

    static func ref(forKey key: String) -> TabRef? {
        if key.hasPrefix("h:") { return .history(url: String(key.dropFirst(2))) }
        if key.hasPrefix("b:") { return .bookmark(url: String(key.dropFirst(2))) }
        if key.hasPrefix("as:") {
            let parts = key.split(separator: ":")
            guard parts.count == 3, let w = Int(parts[1]), let i = Int(parts[2]) else { return nil }
            return .appleScript(windowId: w, index: i)
        }
        guard let colon = key.lastIndex(of: ":"), let tabId = Int(key[key.index(after: colon)...]) else { return nil }
        return .extensionTab(profile: String(key[..<colon]), tabId: tabId)
    }
}
