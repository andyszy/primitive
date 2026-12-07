import Foundation
import LightspeedCore

/// Stand-in until LightspeedEngine lands: case-insensitive prefix / word-start / substring
/// matching with recency tie-breaks, plus the synthetic web rows. Delete when the real engine
/// is wired in Composition.swift.
struct PlaceholderEngine: SearchEngine {
    private static let recentLimit = 9
    private static let rowLimit = 60

    func search(text: String, scope: Scope, mode: SummonMode, snapshot: CatalogSnapshot, now: Date)
        -> SearchResult
    {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var counts: [Scope: Int] = [:]
        let recency = { (it: Item) -> (Int, Double) in
            (snapshot.mruRank[it.id] ?? Int.max, -(it.lastUsed?.timeIntervalSinceReferenceDate ?? -.infinity))
        }

        if q.isEmpty {
            for it in snapshot.items {
                counts[Scope.of(it.kind), default: 0] += 1
                counts[.all, default: 0] += 1
            }
            let pool: [Item]
            if scope == .all {
                pool = snapshot.items.filter { snapshot.mruRank[$0.id] != nil || $0.lastUsed != nil }
            } else {
                pool = snapshot.items.filter { scope.contains($0.kind) }
            }
            let sorted = pool.sorted { a, b in
                let ra = recency(a), rb = recency(b)
                if ra != rb { return ra < rb }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
            let limit = scope == .all ? Self.recentLimit : Self.rowLimit
            return SearchResult(
                rows: sorted.prefix(limit).map { ResultRow(item: $0) },
                counts: counts,
                selectedIndex: 0,
                sectionTitle: scope == .all ? "Recent" : scope.title
            )
        }

        let tokens = q.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        struct Hit {
            var item: Item
            var tier: Int
            var highlights: [Range<Int>]
        }
        var hits: [Hit] = []
        for it in snapshot.items {
            if let (tier, hl) = Self.match(tokens: tokens, item: it) {
                hits.append(Hit(item: it, tier: tier, highlights: hl))
            }
        }
        let fromChrome = mode != .global
        hits.sort { a, b in
            if a.tier != b.tier { return a.tier > b.tier }
            if fromChrome {
                let wa = Self.isWebish(a.item.kind), wb = Self.isWebish(b.item.kind)
                if wa != wb { return wa }
            }
            let ra = recency(a.item), rb = recency(b.item)
            if ra != rb { return ra < rb }
            return a.item.title.localizedCaseInsensitiveCompare(b.item.title) == .orderedAscending
        }

        var synthetic: [ResultRow] = []
        let looksLikeURL = Self.urlFrom(q)
        if let url = looksLikeURL {
            let title =
                switch mode {
                case .chromeAddressBar: "Go to \(q)"
                case .chromeNewTab: "Open \(q) in new tab"
                case .global: "Open \(q)"
                }
            synthetic.append(Self.webRow(key: "open-url", title: title, subtitle: "in your browser", url: url, symbol: "globe"))
        }
        var tail: [ResultRow] = []
        if let ask = URL(string: "https://claude.ai/new?q=\(Self.encode(q))") {
            tail.append(Self.webRow(key: "ask-claude", title: "Ask Claude: \(q)", subtitle: "new chat", url: ask, symbol: "sparkle"))
        }
        if let google = URL(string: "https://www.google.com/search?q=\(Self.encode(q))") {
            tail.append(Self.webRow(key: "google", title: "Search Google for “\(q)”", subtitle: "google.com", url: google, symbol: "magnifyingglass"))
        }

        for h in hits {
            counts[Scope.of(h.item.kind), default: 0] += 1
            counts[.all, default: 0] += 1
        }
        counts[.web, default: 0] += synthetic.count + tail.count
        counts[.all, default: 0] += synthetic.count + tail.count

        let scoped = hits.filter { scope.contains($0.item.kind) }.prefix(Self.rowLimit)
        let rows = synthetic + scoped.map { ResultRow(item: $0.item, titleHighlights: $0.highlights) } + tail
        return SearchResult(rows: rows, counts: counts, selectedIndex: 0, sectionTitle: nil)
    }

    // MARK: matching

    /// Tier 4: title starts with the query. 3: a title word starts with every token.
    /// 2: every token is somewhere in the title. 1: some token only matches subtitle/keywords/url.
    private static func match(tokens: [String], item: Item) -> (Int, [Range<Int>])? {
        let titleChars = Array(item.title.lowercased())
        let canHighlight = titleChars.count == item.title.count
        let whole = tokens.joined(separator: " ")
        if titleChars.starts(with: Array(whole)) {
            return (4, canHighlight ? [0..<whole.count] : [])
        }
        let secondary = ([item.subtitle, item.url?.absoluteString, item.badge].compactMap { $0 } + item.keywords)
            .joined(separator: " ").lowercased()
        var tier = 3
        var highlights: [Range<Int>] = []
        for tok in tokens {
            let t = Array(tok)
            if let r = find(t, in: titleChars, wordStart: true) {
                highlights.append(r)
            } else if let r = find(t, in: titleChars, wordStart: false) {
                tier = min(tier, 2)
                highlights.append(r)
            } else if secondary.contains(tok) {
                tier = min(tier, 1)
            } else {
                return nil
            }
        }
        return (tier, canHighlight ? highlights : [])
    }

    private static func find(_ needle: [Character], in hay: [Character], wordStart: Bool) -> Range<Int>? {
        guard !needle.isEmpty, needle.count <= hay.count else { return nil }
        for i in 0...(hay.count - needle.count) {
            if wordStart, i > 0, hay[i - 1].isLetter || hay[i - 1].isNumber { continue }
            if Array(hay[i..<(i + needle.count)]) == needle { return i..<(i + needle.count) }
        }
        return nil
    }

    private static func isWebish(_ k: ItemKind) -> Bool {
        k == .tab || k == .history || k == .bookmark || k == .web
    }

    // MARK: synthetic rows

    private static func webRow(key: String, title: String, subtitle: String, url: URL, symbol: String) -> ResultRow {
        ResultRow(
            item: Item(
                id: ItemID(source: .web, key: key), kind: .web, title: title, subtitle: subtitle,
                url: url, icon: .symbol(symbol)),
            isSynthetic: true)
    }

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?"))) ?? s
    }

    static func urlFrom(_ q: String) -> URL? {
        guard !q.contains(where: \.isWhitespace) else { return nil }
        let lower = q.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: q) }
        let pattern = #"^(localhost|127\.0\.0\.1|[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,})(:\d+)?(/\S*)?$"#
        guard lower.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return URL(string: (lower.hasPrefix("localhost") || lower.hasPrefix("127.") ? "http://" : "https://") + q)
    }
}
