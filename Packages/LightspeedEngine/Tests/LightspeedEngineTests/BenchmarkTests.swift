import Foundation
import LightspeedCore
import Testing

@testable import LightspeedEngine

@Suite("Benchmark") struct BenchmarkTests {
    /// 5,000 items with realistic titles, built from a fixed seed.
    static let bigSnapshot: Snapshot = {
        var rng = SeededRNG(2026)
        let words = """
            lightspeed launcher design panel controller keyboard chrome tab window session claude
            release notes fix flaky auth test inbox gmail hacker news show linear issue github pull
            request swift concurrency apple developer documentation figma slack terminal xcode notes
            refactor debug profile detection migrate convex schema onboarding copy weekend plan trail
            kauai roadmap planning spec scoping chip search field menu bar icon settings ranking café
            résumé naïve über straße data model view build deploy vercel preview staging production
            """.split(whereSeparator: \.isWhitespace).map(String.init)
        let hosts = ["github.com", "docs.google.com", "linear.app", "news.ycombinator.com", "developer.apple.com",
                     "mail.google.com", "youtube.com", "vercel.com", "stackoverflow.com", "figma.com"]
        let kinds: [ItemKind] = [.tab, .tab, .tab, .history, .history, .bookmark, .session, .window, .app]
        var items: [Item] = []
        var mru: [ItemID] = []
        for n in 0..<5_000 {
            let kind = kinds.randomElement(using: &rng)!
            let count = Int.random(in: 2...8, using: &rng)
            var title = (0..<count).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ")
            title = title.prefix(1).uppercased() + title.dropFirst()
            let host = hosts.randomElement(using: &rng)!
            let id = ItemID(source: "bench", key: "\(n)")
            let used: Date? = Bool.random(using: &rng) ? now.addingTimeInterval(-Double.random(in: 0...1e6, using: &rng)) : nil
            items.append(Item(
                id: id, kind: kind, title: title, subtitle: kind == .session ? "~/code/lightspeed" : host,
                keywords: kind == .app ? ["utility"] : [],
                url: [.tab, .history, .bookmark].contains(kind) ? URL(string: "https://\(host)/\(n)") : nil,
                lastUsed: used, status: kind == .session ? [.running, .waiting, .idle].randomElement(using: &rng) : nil,
                isOpen: kind != .history && kind != .bookmark))
            if n % 20 == 0 { mru.append(id) }
        }
        return Snapshot(items: items, mru: mru)
    }()

    @Test func ranks5000ItemsPerKeystroke() {
        let s = Self.bigSnapshot
        let typed = ["lightspeed launcher", "fix flaky", "github.com/12", "ltspd", "cafe resume", "waiting"]
        let modes: [SummonMode] = [.global, .chromeNewTab]
        var keystrokes = 0
        var worst = Duration.zero
        var worstText = ""
        let clock = ContinuousClock()
        // Warm up once so lazy statics and caches are not timed.
        _ = run("x", s)
        let total = clock.measure {
            for _ in 0..<5 {
                for text in typed {
                    for mode in modes {
                        for n in 0...text.count {
                            let t = clock.measure { _ = run(String(text.prefix(n)), s, mode: mode) }
                            if t > worst { worst = t; worstText = "\"\(text.prefix(n))\" \(mode)" }
                            keystrokes += 1
                        }
                    }
                }
            }
        }
        let mean = total / keystrokes
        print("[benchmark] 5,000 items: \(keystrokes) keystrokes, mean \(mean.ms) ms, worst \(worst.ms) ms (\(worstText))")
        // Generous so a debug build passes too; the release number is what matters.
        #expect(mean < .milliseconds(50))
    }

    /// The same, with visit counts on every page and picks remembered for every prefix typed.
    @Test func ranksWithPicksAndVisitCounts() {
        var rng = SeededRNG(7)
        var items = Self.bigSnapshot.items
        for k in items.indices where [.tab, .history].contains(items[k].kind) {
            items[k].visitCount = Int.random(in: 0...500, using: &rng)
            items[k].typedCount = Int.random(in: 0...40, using: &rng)
        }
        let s = Snapshot(items: items, mru: Self.bigSnapshot.mru)
        let typed = ["lightspeed launcher", "fix flaky", "github.com/12", "ltspd", "cafe resume", "waiting"]
        var memory = PickMemory()
        for (n, text) in typed.enumerated() {
            for k in stride(from: n, to: items.count, by: 97) { memory.record(text: text, item: items[k], now: now) }
        }
        var keystrokes = 0
        let clock = ContinuousClock()
        _ = search(Query(text: "x", now: now), in: s)
        let total = clock.measure {
            for _ in 0..<5 {
                for text in typed {
                    for mode in [SummonMode.global, .chromeNewTab] {
                        for n in 0...text.count {
                            let t = String(text.prefix(n))
                            _ = search(Query(text: t, mode: mode, now: now, learned: memory.scores(for: t, now: now)), in: s)
                            keystrokes += 1
                        }
                    }
                }
            }
        }
        let mean = total / keystrokes
        print("[benchmark] 5,000 items with picks and visit counts: \(keystrokes) keystrokes, mean \(mean.ms) ms")
        #expect(mean < .milliseconds(50))
    }

    @Test func buildingTheSnapshot() {
        let items = Self.bigSnapshot.items
        let clock = ContinuousClock()
        let t = clock.measure { _ = Snapshot(items: items, mru: Self.bigSnapshot.mru) }
        print("[benchmark] building a 5,000-item Snapshot: \(t.ms) ms")
    }
}

extension Duration {
    var ms: String {
        let (s, atto) = components
        return String(format: "%.3f", Double(s) * 1000 + Double(atto) / 1e15)
    }
}
