import Foundation
import LightspeedCore

/// The names picks are remembered under. Stable across launches and snapshot rebuilds.
public enum LearnKey {
    /// An item's own key. Pages (tabs, history, bookmarks) are keyed by host and path, so a tab and
    /// a history entry for the same page share one; everything else by its ItemID.
    public static func item(_ item: Item) -> String {
        if let page = pageKey(item) { return "u:" + page }
        return "i:" + item.id.description
    }

    /// The site key of a page ("s:calendar.google.com"), or nil for anything else.
    public static func site(_ item: Item) -> String? {
        guard let page = pageKey(item) else { return nil }
        return "s:" + URLText.host(ofKey: page)
    }

    static func site(host: Substring) -> String { "s:" + host }

    /// "calendar.google.com/calendar/u/0/r" for any page, without scheme, "www.", query or fragment.
    static func pageKey(_ item: Item) -> String? {
        guard isPage(item.kind), let url = item.url else { return nil }
        let key = URLText.key(url.absoluteString)
        let end = key.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? key.endIndex
        var page = Substring(key[..<end])
        while page.hasSuffix("/") { page = page.dropLast() }
        return page.isEmpty ? nil : String(page)
    }

    static func isPage(_ kind: ItemKind) -> Bool { kind == .tab || kind == .history || kind == .bookmark }

    /// Folded query text with runs of whitespace collapsed: the form picks are stored under.
    public static func text(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for (i, token) in Fold.tokens(Fold.scalars(s)).enumerated() {
            if i > 0 { out.append(" ") }
            for v in token { if let u = Unicode.Scalar(v) { out.append(u) } }
        }
        return String(out)
    }
}

/// Learned scores for one query text: LearnKey → score. Empty means nothing learned.
public struct LearnedScores: Hashable, Sendable {
    public var scores: [String: Double]
    public init(_ scores: [String: Double] = [:]) { self.scores = scores }
    public var isEmpty: Bool { scores.isEmpty }
    public subscript(key: String) -> Double { scores[key] ?? 0 }
    public static let none = LearnedScores()
}

/// What the user picked for what they typed, Quicksilver style. A pure value: the app records
/// picks, asks for scores per keystroke and saves it as JSON.
///
/// Picking an item for "cal" credits "cal" with 1 and "c" and "ca" with 0.5. Pages also credit
/// their site at half that, so a pick of one Calendar page lifts the site's other pages.
/// Scores halve every `halfLife`.
public struct PickMemory: Codable, Sendable, Equatable {
    public static let halfLife: TimeInterval = 14 * 24 * 60 * 60
    static let exactWeight = 1.0
    static let prefixWeight = 0.5
    static let siteFactor = 0.5
    /// Scores below this are forgotten.
    static let floor = 0.02
    /// Longest text remembered, in characters.
    static let maxTextLength = 40
    public static let maxTexts = 2000
    public static let maxKeysPerText = 20

    struct Entry: Codable, Sendable, Equatable {
        /// Score as of `at`.
        var score: Double
        /// Seconds since the reference date.
        var at: Double

        func value(at now: Double) -> Double {
            score * pow(0.5, max(0, now - at) / PickMemory.halfLife)
        }
    }

    /// Text → key → entry.
    var picks: [String: [String: Entry]] = [:]

    public init() {}

    public var isEmpty: Bool { picks.isEmpty }

    /// Records that `item` was picked for `text`.
    public mutating func record(text: String, item: Item, now: Date) {
        var keys = [(LearnKey.item(item), 1.0)]
        if let site = LearnKey.site(item) { keys.append((site, Self.siteFactor)) }
        record(text: text, keys: keys, now: now)
    }

    mutating func record(text: String, keys: [(String, Double)], now: Date) {
        let folded = LearnKey.text(text)
        guard !folded.isEmpty, folded.count <= Self.maxTextLength else { return }
        let t = now.timeIntervalSinceReferenceDate
        var prefix = ""
        for ch in folded {
            prefix.append(ch)
            if ch == " " { continue }
            let weight = prefix.count == folded.count ? Self.exactWeight : Self.prefixWeight
            var entries = picks[prefix] ?? [:]
            for (key, factor) in keys {
                let old = entries[key]?.value(at: t) ?? 0
                entries[key] = Entry(score: old + weight * factor, at: t)
            }
            if entries.count > Self.maxKeysPerText {
                let keep = entries.sorted { $0.value.value(at: t) > $1.value.value(at: t) }.prefix(Self.maxKeysPerText)
                entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            }
            picks[prefix] = entries
        }
        if picks.count > Self.maxTexts { prune(now: now) }
    }

    /// Scores for `text` (exactly as typed, folded), decayed to `now`.
    public func scores(for text: String, now: Date) -> LearnedScores {
        guard !picks.isEmpty, let entries = picks[LearnKey.text(text)] else { return .none }
        let t = now.timeIntervalSinceReferenceDate
        var out: [String: Double] = [:]
        for (key, e) in entries {
            let v = e.value(at: t)
            if v >= Self.floor { out[key] = v }
        }
        return LearnedScores(out)
    }

    /// Drops faded scores, then keeps the `maxTexts` texts with the highest best score.
    public mutating func prune(now: Date) {
        let t = now.timeIntervalSinceReferenceDate
        var best: [(String, Double)] = []
        for (text, entries) in picks {
            let kept = entries.filter { $0.value.value(at: t) >= Self.floor }
            if kept.isEmpty { picks[text] = nil; continue }
            picks[text] = kept
            best.append((text, kept.values.map { $0.value(at: t) }.max() ?? 0))
        }
        if best.count > Self.maxTexts {
            best.sort { ($0.1, $1.0) > ($1.1, $0.0) }
            for (text, _) in best.dropFirst(Self.maxTexts) { picks[text] = nil }
        }
    }
}
