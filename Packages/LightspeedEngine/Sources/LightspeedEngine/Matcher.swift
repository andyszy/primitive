import Foundation

/// The folded query, split into tokens.
struct PreparedQuery {
    /// The whole query, folded, with runs of whitespace collapsed to one space.
    let whole: [UInt32]
    let tokens: [[UInt32]]
    let tokenMasks: [UInt64]
    /// Number of non-whitespace scalars ("how many characters has the user typed").
    let length: Int

    init(_ text: String) {
        let folded = Fold.scalars(text)
        tokens = Fold.tokens(folded)
        tokenMasks = tokens.map(Fold.mask)
        length = tokens.reduce(0) { $0 + $1.count }
        var whole: [UInt32] = []
        for (i, t) in tokens.enumerated() {
            if i > 0 { whole.append(32) }
            whole.append(contentsOf: t)
        }
        self.whole = whole
    }

    var isEmpty: Bool { tokens.isEmpty }
}

/// Tiered matching of one prepared item against one prepared query.
enum Matcher {
    /// The item's tier, or nil if it does not match.
    static func match(_ item: PreparedItem, _ q: PreparedQuery) -> MatchTier? {
        var none: [Int]? = nil
        return match(item, q, highlights: &none)
    }

    /// Same, and when `highlights` is non-nil it receives the folded title positions to highlight.
    static func match(_ item: PreparedItem, _ q: PreparedQuery, highlights: inout [Int]?) -> MatchTier? {
        for m in q.tokenMasks where m & item.mask != m { return nil }

        // The whole query (spaces included) is a prefix of the title.
        if hasPrefix(item.title, at: 0, q.whole) {
            highlights?.append(contentsOf: 0..<q.whole.count)
            return .titlePrefix
        }
        // Otherwise every token must match; the row's tier is the worst token's tier.
        var worst = MatchTier.titlePrefix
        for token in q.tokens {
            guard let tier = tokenTier(token, item, highlights: &highlights) else { return nil }
            worst = min(worst, tier)
        }
        return worst
    }

    private static func tokenTier(
        _ tok: [UInt32], _ item: PreparedItem, highlights: inout [Int]?
    ) -> MatchTier? {
        let title = item.title
        let ws = item.wordStart
        let n = title.count, m = tok.count

        if hasPrefix(title, at: 0, tok) {
            highlights?.append(contentsOf: 0..<m)
            return .titlePrefix
        }
        if m < n {
            for k in 1...(n - m) where ws[k] && title[k] == tok[0] && hasPrefix(title, at: k, tok) {
                highlights?.append(contentsOf: k..<(k + m))
                return .wordPrefix
            }
        }
        if m >= 2 {
            // Initials: each token character starts a title word, in order.
            var qi = 0
            for k in 0..<n where qi < m && ws[k] && title[k] == tok[qi] {
                highlights?.append(k)  // discarded below if the acronym does not complete
                qi += 1
            }
            if qi == m { return .acronym }
            highlights?.removeLast(qi)
        }
        for word in item.secondaryWords where hasPrefix(word, at: 0, tok) { return .keyword }
        if hasPrefix(item.urlKey, at: 0, tok) { return .keyword }

        if let k = firstIndex(of: tok, in: title) {
            highlights?.append(contentsOf: k..<(k + m))
            return .substring
        }
        if fuzzy(tok, title, ws, picked: &highlights) { return .fuzzy }
        return nil
    }

    /// Scattered subsequence with a quality bar (ported from the sketch): prefer the next
    /// character right after the previous one, else the next word start, else the next occurrence.
    /// Adjacent picks score 8, word starts 9, anything else 1, minus a small penalty for gaps.
    ///
    /// Tightened from the sketch: the bar (3.2 per character) must hold after every character,
    /// not just at the end. That makes fuzzy matching monotone: if "abcd" matches, "abc" does too,
    /// so typing another character can never make a fuzzy row appear and jump ahead of the
    /// rows already shown. In practice it means a fuzzy match starts at a word start.
    /// Returns whether `tok` matches; when `picked` is non-nil and it matches, appends the positions.
    static func fuzzy(_ tok: [UInt32], _ title: [UInt32], _ ws: [Bool], picked: inout [Int]?) -> Bool {
        let n = title.count
        var ti = 0
        var score = 0.0
        var prev = -2
        let start = picked?.count ?? 0
        for (count, c) in tok.enumerated() {
            var k = -1
            if ti < n && title[ti] == c {
                k = ti
            } else {
                var first = -1
                var j = ti
                while j < n {
                    if title[j] == c {
                        if first < 0 { first = j }
                        if ws[j] { k = j; break }
                    }
                    j += 1
                }
                if k < 0 { k = first }
            }
            if k >= 0 {
                score += k == prev + 1 ? 8 : ws[k] ? 9 : 1
                score -= Double(min(k - ti, 12)) * 0.15
            }
            if k < 0 || score < Double(count + 1) * 3.2 {
                if let have = picked?.count { picked?.removeLast(have - start) }
                return false
            }
            picked?.append(k)
            prev = k
            ti = k + 1
        }
        return true
    }

    @inline(__always)
    static func hasPrefix(_ s: [UInt32], at k: Int, _ p: [UInt32]) -> Bool {
        if p.isEmpty || k + p.count > s.count { return p.isEmpty }
        var i = 0
        while i < p.count {
            if s[k + i] != p[i] { return false }
            i += 1
        }
        return true
    }

    static func firstIndex(of p: [UInt32], in s: [UInt32]) -> Int? {
        guard !p.isEmpty, p.count <= s.count else { return nil }
        for k in 0...(s.count - p.count) where s[k] == p[0] && hasPrefix(s, at: k, p) { return k }
        return nil
    }
}
