import Foundation
import LightspeedCore

/// Turns Chrome state into Primitive items.
///
/// Item keys:
/// - open tab (extension):   "<profileInstanceId>:<tabId>"
/// - open tab (AppleScript): "as:<windowId>:<tabIndex>" (tab index 1-based, as AppleScript counts)
/// - history:                "h:<url>"
/// - bookmark:               "b:<url>"
public enum ChromeItemMapper {
    public static let bundleID = "com.google.Chrome"
    public static let historyCap = 3000

    /// `profileColors`: 0xRRGGBB by Google account (lowercased), from Chrome's Local State.
    public static func items(
        from state: ChromeState, appleScriptTabs: [AppleScriptTab] = [], profileColors: [String: UInt32] = [:]
    ) -> [Item] {
        let connected = state.connectedProfiles
        let counts = visitCounts(state: state)
        var items: [Item] = []
        var openURLs = Set<String>()
        var openPages = Set<String>()
        if connected.isEmpty {
            for t in appleScriptTabs {
                var it = item(for: t)
                (it.visitCount, it.typedCount) = counts[t.url].map { ($0.visits, $0.typed) } ?? (nil, nil)
                items.append(it)
                openURLs.insert(t.url)
                if let k = pageKey(url: t.url, title: t.title) { openPages.insert(k) }
            }
        } else {
            let showBadge = connected.count > 1
            for p in connected {
                guard let snap = p.tabs else { continue }
                for t in snap.tabs {
                    var it = item(for: t, profile: p, badge: showBadge ? p.label : nil)
                    if showBadge, let e = p.email?.lowercased() { it.badgeColor = profileColors[e] }
                    (it.visitCount, it.typedCount) = counts[t.url].map { ($0.visits, $0.typed) } ?? (nil, nil)
                    items.append(it)
                    openURLs.insert(t.url)
                    if let k = pageKey(url: t.url, title: t.title) { openPages.insert(k) }
                }
            }
        }
        items += historyItems(state: state, excluding: openURLs, openPages: openPages, counts: counts)
        items += bookmarkItems(state: state)
        return items
    }

    /// Visit and typed counts per URL, summed over profiles. Open tabs carry them too (their URLs
    /// are left out of history), so the ranking can tell a site the user lives in.
    public static func visitCounts(state: ChromeState) -> [String: (visits: Int, typed: Int)] {
        var out: [String: (visits: Int, typed: Int)] = [:]
        for p in state.profiles.values {
            for h in p.history where h.visitCount != nil || h.typedCount != nil {
                let have = out[h.url] ?? (0, 0)
                out[h.url] = (have.visits + (h.visitCount ?? 0), have.typed + (h.typedCount ?? 0))
            }
        }
        return out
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
        keywords += siteAliases(url)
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
            icon: url.map { .favicon(pageURL: $0) } ?? .bundleID(bundleID),
            bundleID: bundleID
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
            keywords: (t.isActive ? ["active"] : []) + siteAliases(url),
            url: url,
            isOpen: true,
            icon: url.map { .favicon(pageURL: $0) } ?? .bundleID(bundleID),
            bundleID: bundleID
        )
    }

    /// Names people call a site that may appear nowhere in its address or title. Google Workspace
    /// mail is titled "<Organization> Mail", yet everyone calls it Gmail.
    public static func siteAliases(_ url: URL?) -> [String] {
        switch url?.host()?.lowercased() {
        case "mail.google.com": ["gmail"]
        default: []
        }
    }

    /// "host + title", for telling that two URLs are the same page to the user: SharePoint, Google
    /// Docs and the like reach one document through many URLs that differ only in query strings.
    /// Nil when the page has no title of its own.
    public static func pageKey(url: String, title: String) -> String? {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != url, let host = URL(string: url)?.host()?.lowercased() else { return nil }
        return host + "\u{0}" + t
    }

    /// History from every profile, one row per page (newest visit wins), newest first, at most
    /// `historyCap`. A page is a URL, and URLs on one site with the same title count as one page.
    /// Pages open in a tab (by URL or by host and title) are left out.
    public static func historyItems(
        state: ChromeState, excluding openURLs: Set<String>, openPages: Set<String> = [],
        counts: [String: (visits: Int, typed: Int)]? = nil
    ) -> [Item] {
        let counts = counts ?? visitCounts(state: state)
        // One entry per URL first (newest visit wins), then one per page.
        var byURL: [String: ChromeHistoryEntry] = [:]
        for p in state.profiles.values {
            for h in p.history where !openURLs.contains(h.url) {
                if let have = byURL[h.url], (have.lastVisitTime ?? 0) >= (h.lastVisitTime ?? 0) { continue }
                byURL[h.url] = h
            }
        }
        var best: [String: ChromeHistoryEntry] = [:]
        var pageCounts: [String: (visits: Int, typed: Int)] = [:]
        for h in byURL.values {
            let page = pageKey(url: h.url, title: h.title)
            if let page, openPages.contains(page) { continue }
            let key = page ?? "url:" + h.url
            if let c = counts[h.url] {
                let have = pageCounts[key] ?? (0, 0)
                pageCounts[key] = (have.visits + c.visits, have.typed + c.typed)
            }
            if let have = best[key], ((have.lastVisitTime ?? 0), h.url) >= ((h.lastVisitTime ?? 0), have.url) { continue }
            best[key] = h
        }
        let sorted = best.sorted {
            (($0.value.lastVisitTime ?? 0), $1.value.url) > (($1.value.lastVisitTime ?? 0), $0.value.url)
        }
        return sorted.prefix(historyCap).compactMap { key, h in
            guard let url = URL(string: h.url) else { return nil }
            return Item(
                id: ItemID(source: .chrome, key: "h:\(h.url)"),
                kind: .history,
                title: h.title.isEmpty ? h.url : h.title,
                subtitle: url.host(),
                detail: h.url,
                keywords: siteAliases(url),
                url: url,
                lastUsed: h.lastVisitTime.map { Date(timeIntervalSince1970: $0 / 1000) },
                isOpen: false,
                icon: .favicon(pageURL: url),
                bundleID: bundleID,
                visitCount: pageCounts[key]?.visits,
                typedCount: pageCounts[key]?.typed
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
                        keywords: siteAliases(url),
                        url: url,
                        isOpen: false,
                        icon: .favicon(pageURL: url),
                        bundleID: bundleID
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
