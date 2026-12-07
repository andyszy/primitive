import Foundation
import LightspeedCore

/// Ranks `snapshot` for `query`. Pure: the same inputs always give the same Results.
/// See README.md for the rules in plain words.
public func search(_ query: Query, in snapshot: Snapshot) -> Results {
    let index = snapshot.index
    let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)

    // Rule 6: address bar summoned and the text is still the current URL → recents, with Reload first.
    if case .chromeAddressBar(let current?) = query.mode, text == current.absoluteString {
        var results = recents(query, index)
        let reload = Item(
            id: ItemID(source: .web, key: "reload"), kind: .web, title: "Reload this tab",
            subtitle: URLText.host(ofKey: URLText.key(current.absoluteString)).description,
            url: current, icon: .symbol("arrow.clockwise"))
        results.rows.insert(ResultRow(item: reload, tier: nil, titleMatchRanges: [], verb: .reload), at: 0)
        results.selectedIndex = 0
        return results
    }

    let q = PreparedQuery(text)
    if q.isEmpty { return recents(query, index) }
    return matches(query, text: text, q, index)
}

// MARK: - Eligibility

/// Kinds that come from the web (history, bookmarks, synthetic rows).
private func isWebKind(_ kind: ItemKind) -> Bool {
    kind == .history || kind == .bookmark || kind == .web
}

/// Whether an item of `kind` may appear when the chip `scope` is active.
/// History and bookmarks need typed text, and outside Chrome they only appear in the Web scope.
private func eligible(_ item: Item, in scope: Scope, query: Query, hasText: Bool) -> Bool {
    let kind = item.kind, mode = query.mode
    guard scope.contains(kind) else { return false }
    if scope == .thisApp { return query.appBundleID != nil && item.bundleID == query.appBundleID }
    if isWebKind(kind) { return hasText && (mode.isChrome || scope == .web) }
    return true
}

// MARK: - Empty query

/// Rule 4. With the All scope: items in the MRU list, open items, and items used within
/// `Query.recentWindow`, in recency order. With any other scope: every item in that scope.
private func recents(_ query: Query, _ index: SnapshotIndex) -> Results {
    func shows(_ i: Int, in scope: Scope) -> Bool {
        let item = index.items[i]
        guard eligible(item, in: scope, query: query, hasText: false) else { return false }
        if scope != .all { return true }
        if index.mruPosition[i] != nil || item.isOpen { return true }
        // Recent folders, notes and pages are many: only ones you opened from here show untyped.
        if item.kind == .document { return false }
        if let used = item.lastUsed { return query.now.timeIntervalSince(used) <= Query.recentWindow }
        return false
    }

    var counts: [Scope: Int] = [:]
    for scope in Scope.allCases {
        counts[scope] = index.items.indices.reduce(0) { $0 + (shows($1, in: scope) ? 1 : 0) }
    }

    var rows: [ResultRow] = []
    for i in index.byRank where shows(i, in: query.scope) {
        if rows.count >= query.maxRows { break }
        rows.append(ResultRow(item: index.items[i], tier: nil, titleMatchRanges: [], verb: verb(for: index.items[i], query.mode)))
    }
    // Row 0 is where the user is now, so Enter on the default selection flips back to the previous thing.
    let onCurrent = index.current.map { rows.first?.item.id == index.items[$0].id } ?? false
    let selected = onCurrent && rows.count >= 2 ? 1 : 0
    return Results(rows: rows, counts: counts, selectedIndex: selected)
}

// MARK: - Non-empty query

private func matches(_ query: Query, text: String, _ q: PreparedQuery, _ index: SnapshotIndex) -> Results {
    let mode = query.mode

    // 1. Tier every item (each one can appear in at least one scope).
    var hitIndex: [Int] = []
    var hitTier: [MatchTier] = []
    for i in index.items.indices {
        guard let tier = Matcher.match(index.prepared[i], q) else { continue }
        // Rule 3: one character only matches the first two tiers.
        if q.length == 1 && tier < .wordPrefix { continue }
        hitIndex.append(i)
        hitTier.append(tier)
    }

    // 2. Per scope: drop fuzzy rows when 3+ characters and a better row exists in that scope (rule 3).
    func kept(in scope: Scope) -> [Int] {  // positions into hitIndex
        var members: [Int] = []
        var best: MatchTier?
        for h in hitIndex.indices where eligible(index.items[hitIndex[h]], in: scope, query: query, hasText: true) {
            members.append(h)
            best = max(best ?? hitTier[h], hitTier[h])
        }
        if q.length >= 3, let best, best > .fuzzy {
            members.removeAll { hitTier[$0] == .fuzzy }
        }
        return members
    }
    var counts: [Scope: Int] = [:]
    var visible: [Int] = []
    for scope in Scope.allCases {
        let k = kept(in: scope)
        counts[scope] = k.count
        if scope == query.scope { visible = k }
    }

    // 3. Synthetic rows that lead (rule 5, rule 6).
    var lead: [ResultRow] = []
    var switchTab: Int?
    if let url = URLText.detect(text) {
        if mode == .chromeNewTab, query.scope == .all || query.scope == .tabs, let tab = openTab(matching: url, index) {
            switchTab = tab
            lead.append(ResultRow(item: index.items[tab], tier: nil, titleMatchRanges: [], verb: .switchToOpenTab))
        }
        lead.append(openURLRow(text: text, url: url, mode: mode))
    }

    // 4. Order: tier (best first), then in Chrome modes web-ish kinds first, then recency rank.
    //    Packed into one integer per row; rank is unique, so the order is total.
    var keys: [UInt64] = []
    keys.reserveCapacity(visible.count)
    for h in visible {
        let i = hitIndex[h]
        if i == switchTab { continue }
        let tierKey = UInt64(MatchTier.titlePrefix.rawValue - hitTier[h].rawValue)
        let group: UInt64 = mode.isChrome && !isWebish(index.items[i].kind) ? 1 : 0
        keys.append(tierKey << 40 | group << 32 | UInt64(index.rank[i]))
    }
    keys.sort()

    var rows = lead
    for key in keys.prefix(max(0, query.maxRows)) {
        let i = index.byRank[Int(key & 0xFFFF_FFFF)]
        let item = index.items[i]
        var hl: [Int]? = []
        let tier = Matcher.match(index.prepared[i], q, highlights: &hl)
        rows.append(ResultRow(item: item, tier: tier, titleMatchRanges: ranges(hl ?? [], in: item.title), verb: verb(for: item, mode)))
    }

    // 5. Always last for any non-empty query (rule 5).
    rows.append(askClaudeRow(text))
    rows.append(googleRow(text, mode: mode))
    return Results(rows: rows, counts: counts, selectedIndex: 0)
}

/// Tabs, history, bookmarks and web rows: what Chrome modes put first within a tier.
private func isWebish(_ kind: ItemKind) -> Bool { kind == .tab || isWebKind(kind) }

/// The most recent open tab showing `url`: an exact match (ignoring scheme, "www." and trailing
/// slashes) wins; if the typed URL has no path, a tab on the same host also counts.
private func openTab(matching url: URL, _ index: SnapshotIndex) -> Int? {
    let typed = URLText.key(url.absoluteString)
    let typedHost = URLText.host(ofKey: typed)
    let hostOnly = typedHost.count == typed.count
    var exact: Int?
    var sameHost: Int?
    for i in index.byRank {  // most recent first
        let item = index.items[i]
        guard item.kind == .tab, item.isOpen, item.url != nil else { continue }
        let p = index.prepared[i]
        if exact == nil && p.urlKeyText == typed { exact = i; break }
        if sameHost == nil && hostOnly && p.hostKeyText == typedHost { sameHost = i }
    }
    return exact ?? sameHost
}

// MARK: - Rows

private func verb(for item: Item, _ mode: SummonMode) -> Verb {
    switch item.kind {
    case .tab, .window: .switchTo
    case .session: .resume
    case .app: item.isOpen ? .switchTo : .open
    case .document: item.isOpen ? .switchTo : .open
    case .history, .bookmark, .web: pageVerb(mode)
    }
}

private func pageVerb(_ mode: SummonMode) -> Verb {
    switch mode {
    case .global: .open
    case .chromeAddressBar: .goInCurrentTab
    case .chromeNewTab: .openInNewTab
    }
}

private func openURLRow(text: String, url: URL, mode: SummonMode) -> ResultRow {
    let (title, subtitle): (String, String) =
        switch mode {
        case .global: ("Open \(text)", "in Google Chrome")
        case .chromeAddressBar: ("Go to \(text)", "in the current tab")
        case .chromeNewTab: ("Open \(text) in new tab", "new Chrome tab")
        }
    let item = Item(id: ItemID(source: .web, key: "open"), kind: .web, title: title, subtitle: subtitle,
                    url: url, icon: .symbol("globe"))
    return ResultRow(item: item, tier: nil, titleMatchRanges: [], verb: pageVerb(mode))
}

private func askClaudeRow(_ text: String) -> ResultRow {
    let item = Item(id: ItemID(source: .web, key: "ask"), kind: .web, title: "Ask Claude: \(text)",
                    subtitle: "new chat", url: URL(string: "claude://claude.ai/new?q=" + percentEncode(text)),
                    icon: .symbol("sparkle"))
    return ResultRow(item: item, tier: nil, titleMatchRanges: [], verb: .askClaude)
}

private func googleRow(_ text: String, mode: SummonMode) -> ResultRow {
    let subtitle =
        switch mode {
        case .global: "google.com"
        case .chromeAddressBar: "in the current tab"
        case .chromeNewTab: "in a new tab"
        }
    let item = Item(id: ItemID(source: .web, key: "google"), kind: .web,
                    title: "Search Google for \u{201C}\(text)\u{201D}", subtitle: subtitle,
                    url: URL(string: "https://www.google.com/search?q=" + percentEncode(text)),
                    icon: .symbol("magnifyingglass"))
    return ResultRow(item: item, tier: nil, titleMatchRanges: [], verb: .searchGoogle)
}

/// Percent-encodes everything except RFC 3986 unreserved characters, so "&", "+", "#" and spaces
/// survive as data inside a query parameter.
func percentEncode(_ s: String) -> String {
    var allowed = CharacterSet()
    allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
}

/// Turns folded-title positions into merged ranges of the original title.
private func ranges(_ positions: [Int], in title: String) -> [Range<String.Index>] {
    guard !positions.isEmpty else { return [] }
    let origins = Fold.scalarsWithOrigins(title).origins
    let chars = Set(positions.compactMap { origins.indices.contains($0) ? origins[$0] : nil }).sorted()
    guard !chars.isEmpty else { return [] }
    var bounds = Array(title.indices)
    bounds.append(title.endIndex)
    var result: [Range<String.Index>] = []
    var start = chars[0], end = chars[0]
    for c in chars.dropFirst() {
        if c == end + 1 { end = c; continue }
        result.append(bounds[start]..<bounds[end + 1])
        start = c
        end = c
    }
    result.append(bounds[start]..<bounds[end + 1])
    return result
}
