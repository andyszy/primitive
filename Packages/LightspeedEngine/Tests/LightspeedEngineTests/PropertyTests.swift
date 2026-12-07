import Foundation
import LightspeedCore
import Testing

@testable import LightspeedEngine

/// A deterministic random number generator (SplitMix64), so property tests are reproducible.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Stability while typing") struct TypingStabilityTests {
    /// Words people type, taken from the fixture's titles, subtitles and keywords.
    ///
    /// The top row can legitimately change when it stops containing what you typed: in new-tab
    /// mode "pan" puts the bookmark "…Guidelines: Panels" first, and "panelc" no longer matches
    /// it. So this literal check uses words whose top row at 3 characters goes on to contain the
    /// whole word. `generalInvariantOverRandomPrefixes` checks the rule that holds for any text.
    static let words = [
        "lightspeed", "launcher", "panel", "keyboard", "chrome", "fix", "flaky",
        "inbox", "hacker", "show", "linear", "release", "refactor", "debug", "terminal", "slack",
        "figma", "notes", "design", "documentation", "github", "waiting", "running",
        "scoping", "settings", "migrate", "onboarding", "weekend", "trail", "youtube",
    ]

    @Test(arguments: words, [SummonMode.global, .chromeNewTab])
    func topRowHoldsAndSurvivorsKeepTheirOrder(_ word: String, _ mode: SummonMode) {
        let s = Fixture.sketch.snapshot
        var previous: [ResultRow]?
        var top: ItemID?
        for n in 1...word.count {
            let prefix = String(word.prefix(n))
            let rows = run(prefix, s, mode: mode, maxRows: 1000).itemRows
            if n >= 3 {
                if let top { #expect(rows.first?.item.id == top, "top row changed at \(prefix)") }
                top = rows.first?.item.id
            }
            if let previous { expectSurvivorsKeepOrder(previous, rows, prefix) }
            previous = rows
        }
    }

    /// The guarantee that holds for any text, not just whole words: typing one more character
    /// never raises a tier, and order within unchanged tiers never flips.
    @Test func generalInvariantOverRandomPrefixes() {
        let s = Fixture.sketch.snapshot
        let titles = Fixture.sketch.items.map(\.title)
        var rng = SeededRNG(42)
        for _ in 0..<200 {
            let title = titles.randomElement(using: &rng)!.lowercased()
            let start = Int.random(in: 0..<max(1, title.count - 3), using: &rng)
            let text = String(title.dropFirst(start).prefix(12)).filter { !$0.isWhitespace }
            guard text.count >= 4 else { continue }
            var previous = run(String(text.prefix(3)), s, maxRows: 1000).itemRows
            for n in 4...text.count {
                let prefix = String(text.prefix(n))
                let rows = run(prefix, s, maxRows: 1000).itemRows
                let before = Dictionary(previous.map { ($0.item.id, $0.tier!) }, uniquingKeysWith: { a, _ in a })
                for row in rows {
                    if let old = before[row.item.id] { #expect(row.tier! <= old, "tier rose at \(prefix)") }
                }
                expectSurvivorsKeepOrder(previous, rows, prefix)
                // If the old top row kept its tier, it is still the top row.
                if let oldTop = previous.first, let now = rows.first(where: { $0.item.id == oldTop.item.id }),
                    now.tier == oldTop.tier
                {
                    #expect(rows.first?.item.id == oldTop.item.id, "top row changed at \(prefix)")
                }
                previous = rows
            }
        }
    }

    private func expectSurvivorsKeepOrder(_ before: [ResultRow], _ after: [ResultRow], _ prefix: String) {
        let oldTier = Dictionary(before.map { ($0.item.id, $0.tier) }, uniquingKeysWith: { a, _ in a })
        let oldPos = Dictionary(before.enumerated().map { ($1.item.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Rows present in both lists whose tier did not change.
        let stable = after.filter { oldTier[$0.item.id] != nil && oldTier[$0.item.id]! == $0.tier }
        let positions = stable.map { oldPos[$0.item.id]! }
        #expect(positions == positions.sorted(), "survivors reordered at \(prefix)")
    }
}

@Suite("Determinism") struct DeterminismTests {
    static let queries = ["", "l", "li", "lig", "light", "lightspeed l", "fix test", "gh", "waiting",
                          "news.ycombinator.com", "café", "ltspd", "zzz"]

    @Test func sameInputSameOutput() {
        let s = Fixture.sketch.snapshot
        for text in Self.queries {
            for mode in [SummonMode.global, .chromeNewTab, .chromeAddressBar(currentURL: nil)] {
                #expect(run(text, s, mode: mode) == run(text, s, mode: mode))
            }
        }
    }

    @Test func inputOrderDoesNotMatter() {
        let f = Fixture.sketch
        let base = f.snapshot
        var rng = SeededRNG(7)
        for _ in 0..<10 {
            let shuffled = Snapshot(items: f.items.shuffled(using: &rng), mru: f.mru)
            for text in Self.queries {
                for scope in Scope.allCases {
                    let a = run(text, base, scope: scope, mode: .chromeNewTab)
                    let b = run(text, shuffled, scope: scope, mode: .chromeNewTab)
                    #expect(a == b, "\(text) \(scope)")
                }
            }
        }
    }

    @Test func duplicateIDsKeepTheFirstItem() {
        let a = item("First", key: "same"), b = item("Second", key: "same")
        #expect(Snapshot(items: [a, b]).items.map(\.title) == ["First"])
    }
}
