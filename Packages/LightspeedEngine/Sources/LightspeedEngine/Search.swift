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
    let learned = query.learned
    let sites = index.sites

    // 1. Tier every item (each one can appear in at least one scope), and look up what the user
    //    picked it for before.
    var hitIndex: [Int] = []
    var hitTier: [MatchTier] = []
    var hitPicked: [Double] = []
    for i in index.items.indices {
        guard let tier = Matcher.match(index.prepared[i], q) else { continue }
        let picked = learned.isEmpty ? 0 : learned[index.prepared[i].learnKey]
        // Rule 3: one character only matches the first two tiers, unless the user picked this row for it.
        if q.length == 1 && tier < .wordPrefix && picked == 0 { continue }
        hitIndex.append(i)
        hitTier.append(tier)
        hitPicked.append(picked)
    }

    func siteLearned(_ s: Int32) -> Double { learned.isEmpty ? 0 : learned[sites[Int(s)].learnKey] }
    /// The site's title or host starts with the query (rule 22).
    func startsSite(_ h: Int, _ s: Int32) -> Bool {
        hitTier[h] >= .wordPrefix || Matcher.hasPrefix(sites[Int(s)].host, at: 0, q.whole)
    }
    /// The one page per site that gets the site's boost: the most picked, then an open tab, then
    /// the shortest URL (the root page), then the most recent.
    func representatives(_ members: [Int]) -> [Int32: Int] {
        var rep: [Int32: Int] = [:]
        for h in members {
            let i = hitIndex[h], s = index.site[i]
            guard s >= 0 else { continue }
            if let o = rep[s] {
                let j = hitIndex[o]
                let better: Bool
                if hitPicked[h] != hitPicked[o] {
                    better = hitPicked[h] > hitPicked[o]
                } else if (index.items[i].kind == .tab) != (index.items[j].kind == .tab) {
                    better = index.items[i].kind == .tab
                } else if index.prepared[i].urlKey.count != index.prepared[j].urlKey.count {
                    better = index.prepared[i].urlKey.count < index.prepared[j].urlKey.count
                } else {
                    better = index.rank[i] < index.rank[j]
                }
                if !better { continue }
            }
            rep[s] = h
        }
        return rep
    }

    // Rule 23: in the global panel's All scope, a few sites the user picked or lives in get in,
    // one page per site.
    var admitted = Set<Int>()
    if mode == .global {
        let pages = hitIndex.indices.filter { index.site[hitIndex[$0]] >= 0 }
        var picks: [(h: Int, learned: Double, prior: Double)] = []
        for (s, h) in representatives(pages) where isWebKind(index.items[hitIndex[h]].kind) {
            let l = max(hitPicked[h], siteLearned(s))
            let prior = sites[Int(s)].prior
            if l > 0 || (prior >= SitePrior.medium && startsSite(h, s)) { picks.append((h, l, prior)) }
        }
        picks.sort { a, b in
            if a.learned != b.learned { return a.learned > b.learned }
            if a.prior != b.prior { return a.prior > b.prior }
            return index.rank[hitIndex[a.h]] < index.rank[hitIndex[b.h]]
        }
        admitted = Set(picks.prefix(maxAdmittedSites).map(\.h))
    }

    // 2. Per scope: drop fuzzy rows when 3+ characters and a better row exists in that scope (rule 3).
    func kept(in scope: Scope) -> [Int] {  // positions into hitIndex
        var members: [Int] = []
        var best: MatchTier?
        for h in hitIndex.indices
        where eligible(index.items[hitIndex[h]], in: scope, query: query, hasText: true)
            || (scope == .all && admitted.contains(h))
        {
            members.append(h)
            best = max(best ?? hitTier[h], hitTier[h])
        }
        if q.length >= 3, let best, best > .fuzzy {
            members.removeAll { hitTier[$0] == .fuzzy && hitPicked[$0] == 0 }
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
    //    Typing an address puts the open tabs it matches first, so Enter goes to the tab you already
    //    have instead of opening a duplicate: the tab on that URL or host, then other open tabs whose
    //    title or address contains the text ("gmail.com" finds Gmail tabs on mail.google.com).
    var lead: [ResultRow] = []
    var leadTabs = Set<Int>()
    if let url = URLText.detect(text) {
        if query.scope == .all || query.scope == .tabs {
            var tabs = openTabs(matching: url, index)
            let matching = visible
                .filter { h in
                    let item = index.items[hitIndex[h]]
                    return item.kind == .tab && item.isOpen && hitTier[h] > .fuzzy
                }
                .map { hitIndex[$0] }
                .sorted { index.rank[$0] < index.rank[$1] }
            for i in matching where tabs.count < maxLeadTabs && !tabs.contains(i) { tabs.append(i) }
            let tabVerb: Verb = mode == .chromeNewTab ? .switchToOpenTab : .switchTo
            for i in tabs {
                leadTabs.insert(i)
                var hl: [Int]? = []
                let tier = Matcher.match(index.prepared[i], q, highlights: &hl)
                let item = index.items[i]
                lead.append(ResultRow(item: item, tier: tier, titleMatchRanges: ranges(hl ?? [], in: item.title), verb: tabVerb))
            }
        }
        lead.append(openURLRow(text: text, url: url, mode: mode))
    }

    // 4. Order: rows the user picked for this text first (most picked first, rule 21); then busy
    //    sites (rule 22); then tier (best first), then in Chrome modes web-ish kinds first, then
    //    recency rank. Packed into one integer per row; rank is unique, so the order is total.
    //    Bits: band (4) · score (16) · group (4) · rank (32).
    let rep = representatives(visible)
    var keys: [UInt64] = []
    keys.reserveCapacity(visible.count)
    for h in visible {
        let i = hitIndex[h]
        if leadTabs.contains(i) { continue }
        var band = 2 + 2 * UInt64(MatchTier.titlePrefix.rawValue - hitTier[h].rawValue)
        var score: UInt64 = 0
        var picked = hitPicked[h]
        let s = index.site[i]
        if s >= 0, rep[s] == h {
            picked = max(picked, siteLearned(s))
            let prior = sites[Int(s)].prior
            if picked == 0 && prior >= SitePrior.medium && startsSite(h, s) {
                if prior >= SitePrior.heavy {
                    band = 1
                    score = scoreBits(prior)
                } else {
                    band = min(band, 3)
                }
            }
        }
        if picked > 0 {
            band = 0
            score = scoreBits(picked)
        }
        let group: UInt64 = mode.isChrome && !isWebish(index.items[i].kind) ? 1 : 0
        keys.append(band << 52 | score << 36 | group << 32 | UInt64(index.rank[i]))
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

    // 5. Always last for any non-empty query (rule 5). Over Chrome, Google comes first, so new text
    //    typed after ⌘L or ⌘T searches the web; elsewhere Claude does.
    if mode.isChrome {
        rows.append(googleRow(text, mode: mode))
        rows.append(askClaudeRow(text))
    } else {
        rows.append(askClaudeRow(text))
        rows.append(googleRow(text, mode: mode))
    }
    return Results(rows: rows, counts: counts, selectedIndex: 0)
}

/// Most history or bookmark rows rule 23 lets into the global All scope.
let maxAdmittedSites = 3

/// Most open tabs a typed address lifts above the "Open …" row.
let maxLeadTabs = 5

/// A score as 16 bits that sort higher scores first.
private func scoreBits(_ x: Double) -> UInt64 {
    0xFFFF - UInt64(min(65535, max(0, (x * 256).rounded())))
}

/// Tabs, history, bookmarks and web rows: what Chrome modes put first within a tier.
private func isWebish(_ kind: ItemKind) -> Bool { kind == .tab || isWebKind(kind) }

/// Hosts that send you somewhere else, so typing one finds tabs on the other.
private let hostAliases: [String: String] = ["gmail.com": "mail.google.com"]

/// Open tabs showing `url`, most recent first: the most recent exact match (ignoring scheme,
/// "www." and trailing slashes) if there is one; otherwise, when the typed URL has no path, the
/// tabs on that host (or the host it redirects to, such as gmail.com to mail.google.com).
private func openTabs(matching url: URL, _ index: SnapshotIndex) -> [Int] {
    let typed = URLText.key(url.absoluteString)
    let typedHost = URLText.host(ofKey: typed)
    let hostOnly = typedHost.count == typed.count
    var hosts: Set<String> = [String(typedHost)]
    if let alias = hostAliases[String(typedHost)] { hosts.insert(alias) }
    var sameHost: [Int] = []
    for i in index.byRank {  // most recent first
        let item = index.items[i]
        guard item.kind == .tab, item.isOpen, item.url != nil else { continue }
        let p = index.prepared[i]
        if p.urlKeyText == typed { return [i] }
        if hostOnly && hosts.contains(String(p.hostKeyText)) { sameHost.append(i) }
    }
    return sameHost
}

// MARK: - Rows

private func verb(for item: Item, _ mode: SummonMode) -> Verb {
    switch item.kind {
    case .tab, .window: .switchTo
    case .session: .resume
    case .app: item.isOpen ? .switchTo : .open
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
