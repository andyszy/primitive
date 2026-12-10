import Foundation
import LightspeedCore
import Testing

@testable import LightspeedEngine

// MARK: - Rule 1: match tiers

@Suite("Rule 1: match tiers") struct TierTests {
    let design = item("Lightspeed launcher design", kind: .session, subtitle: "~/code/lightspeed",
                      url: "https://github.com/acme/api")

    @Test func eachTier() {
        #expect(tier("light", design) == .titlePrefix)
        #expect(tier("laun", design) == .wordPrefix)
        #expect(tier("lld", design) == .acronym)
        #expect(tier("code", design) == .keyword)       // subtitle word
        #expect(tier("github", design) == .keyword)     // host word
        #expect(tier("github.com/acme", design) == .keyword)  // URL prefix
        #expect(tier("speed", design) == .substring)
        #expect(tier("ltspd", design) == .fuzzy)
        #expect(tier("zzz", design) == nil)
    }

    @Test func tiersAreOrderedBestFirst() {
        #expect(MatchTier.titlePrefix > .wordPrefix)
        #expect(MatchTier.wordPrefix > .acronym)
        #expect(MatchTier.acronym > .keyword)
        #expect(MatchTier.keyword > .substring)
        #expect(MatchTier.substring > .fuzzy)
    }

    @Test func urlPathWordsAreNotKeywords() {
        // Only the host is searched as words; "acme" sits in the path.
        #expect(tier("acme", design) == nil)
    }

    @Test func fuzzyHasAQualityBar() {
        // Letters scattered far apart with no word starts are rejected.
        #expect(tier("ieg", design) == nil)
        // The bar holds after every character, so a fuzzy match starts at a word start…
        #expect(tier("ightsp", design) == .substring)
        #expect(tier("igtsp", design) == nil)
        // …and if a longer token matches fuzzily, every shorter prefix of it matches too.
        #expect(tier("ltsp", design) == .fuzzy && tier("lts", design) == .fuzzy)
    }

    @Test func multiWordTakesTheWorstWord() {
        #expect(tier("lightspeed launcher", design) == .titlePrefix)  // whole query is a prefix
        #expect(tier("launcher light", design) == .wordPrefix)
        #expect(tier("design speed", design) == .substring)
        #expect(tier("design zzz", design) == nil)                    // every word must match
    }

    @Test func caseAndDiacriticInsensitive() {
        let cafe = item("Café Résumé")
        #expect(tier("cafe", cafe) == .titlePrefix)
        #expect(tier("RÉSU", cafe) == .wordPrefix)
        #expect(tier("resume", cafe) == .wordPrefix)
        #expect(tier("CAFÉ", item("cafe")) == .titlePrefix)
    }

    @Test func highlightsPointIntoTheOriginalTitle() {
        let s = Snapshot(items: [item("Crème brûlée recipe")])
        #expect(highlighted(run("brul", s).rows[0]) == ["brûl"])
        #expect(highlighted(run("cbr", s).rows[0]) == ["C", "b", "r"])
        let d = Snapshot(items: [design])
        #expect(highlighted(run("laun", d).rows[0]) == ["laun"])
        #expect(highlighted(run("lightspeed la", d).rows[0]) == ["Lightspeed la"])
        #expect(highlighted(run("design light", d).rows[0]) == ["Light", "design"])
        #expect(run("code", d).rows[0].titleMatchRanges.isEmpty)  // keyword matches highlight nothing
    }
}

// MARK: - Rule 2: ordering

@Suite("Rule 2: ordering") struct OrderingTests {
    @Test func tierThenMRUThenLastUsedThenOpenThenTitleThenID() {
        let items = [
            item("Alpha zeta", key: "1", lastUsed: minutesAgo(1)),            // wordPrefix "zeta" -> no
            item("Zeta prefix", key: "2"),                                  // titlePrefix
            item("Zeta in mru", key: "3"),                                  // titlePrefix, MRU 0
            item("Zeta used recently", key: "4", lastUsed: minutesAgo(5)),  // titlePrefix, lastUsed
            item("Zeta used earlier", key: "5", lastUsed: minutesAgo(50)),
            item("Zeta closed b", key: "6", isOpen: false),
            item("Zeta open b", key: "7"),
            item("Zeta same", key: "9"),
            item("Zeta same", key: "8"),
        ]
        let s = Snapshot(items: items, mru: [ItemID(source: "test", key: "3")])
        let r = run("zeta", s)
        #expect(r.itemRows.map(\.item.id.key) == ["3", "4", "5", "7", "2", "8", "9", "6", "1"])
        #expect(r.itemRows.last?.tier == .wordPrefix)
    }
}

// MARK: - Rule 3: stability filters

@Suite("Rule 3: one character, and dropping fuzzy rows") struct StabilityFilterTests {
    @Test func oneCharacterOnlyMatchesTheFirstTwoTiers() {
        let s = Snapshot(items: [
            item("Apple"), item("Big Apple"), item("Banana"), item("Xylophone", keywords: ["alpha"]),
        ])
        #expect(Set(run("a", s).itemTitles) == ["Apple", "Big Apple"])
    }

    @Test func threeCharactersDropFuzzyWhenSomethingBetterExists() {
        let s = Snapshot(items: [item("Lightspeed"), item("Little toy spider")])
        #expect(tier("ltspd", item("Little toy spider")) == .fuzzy)
        #expect(run("lig", s).itemTitles == ["Lightspeed"])
        // Two characters keep fuzzy rows.
        let two = Snapshot(items: [item("Lsat"), item("Lightspeed")])
        #expect(tier("ls", item("Lightspeed")) == .fuzzy)
        #expect(run("ls", two).itemTitles == ["Lsat", "Lightspeed"])
    }

    @Test func fuzzyRowsStayWhenTheyAreAllThereIs() {
        let s = Snapshot(items: [item("Lightspeed"), item("Something else")])
        let r = run("ltspd", s)
        #expect(r.itemTitles == ["Lightspeed"])
        #expect(r.itemRows[0].tier == .fuzzy)
    }

    @Test func theFuzzyRuleIsAppliedPerScope() {
        // In All, the tab's substring match hides the fuzzy app; in Apps the app is all there is.
        let s = Snapshot(items: [item("Normal mode", kind: .tab), item("Map Library", kind: .app)])
        #expect(tier("mal", item("Map Library")) == .fuzzy)
        #expect(run("mal", s).itemTitles == ["Normal mode"])
        #expect(run("mal", s, scope: .apps).itemTitles == ["Map Library"])
        #expect(run("mal", s).counts[.apps] == 1)
    }
}

// MARK: - Rule 4: empty query

@Suite("Rule 4: empty query shows recents") struct RecentsTests {
    let f = Fixture.sketch

    @Test func recentsStartWithTheCurrentItemAndSelectTheSecond() {
        let r = run("", f.snapshot)
        #expect(r.rows[0].item.title == "Lightspeed — PanelController.swift")
        #expect(r.selectedIndex == 1)
        #expect(r.rows[1].item.title == "Xcode")  // the Xcode app is also at MRU 0
        #expect(r.rows.allSatisfy { $0.tier == nil })
    }

    @Test func recentsFollowMRUOrderAndSkipStaleClosedItems() {
        let r = run("", f.snapshot, maxRows: 500)
        let mruTitles = f.mru.map { id in f.items.first { $0.id == id }!.title }
        let shown = r.itemTitles
        // Every MRU item comes first, in MRU order.
        #expect(Array(shown.prefix(mruTitles.count)) == mruTitles)
        // Then open items that are not in the MRU list (Messages is running).
        #expect(shown.dropFirst(mruTitles.count).contains("Messages"))
        // Not running, never used: not a recent.
        #expect(!shown.contains("Safari"))
        // No history or bookmarks without text.
        #expect(!r.itemRows.contains { $0.item.kind == .history || $0.item.kind == .bookmark })
    }

    @Test func recentlyUsedMeansInTheMRUListOpenOrUsedInTheLastDay() {
        let s = Snapshot(items: [
            item("Used an hour ago", lastUsed: minutesAgo(60), isOpen: false),
            item("Used two days ago", lastUsed: minutesAgo(2 * 24 * 60), isOpen: false),
            item("Open, never used"),
        ])
        #expect(run("", s).itemTitles == ["Used an hour ago", "Open, never used"])
        #expect(run("", s).selectedIndex == 0)  // no MRU, so row 0 is not "where you are"
    }

    @Test func waitingSessionsAreNotPinned() {
        let r = run("", f.snapshot)
        let waiting = r.rows.firstIndex { $0.item.title == "Fix flaky auth test" }!
        let mruPos = f.mru.firstIndex(of: f.item("Fix flaky auth test").id)!
        #expect(waiting == mruPos)
        #expect(waiting > 3)
    }

    @Test func aScopeWithNoTextListsEverythingInIt() {
        let apps = run("", f.snapshot, scope: .apps)
        #expect(apps.itemTitles.count == f.items.filter { $0.kind == .app }.count)
        #expect(apps.itemTitles.first == "Xcode")
        #expect(apps.selectedIndex == 0)  // row 0 is not the item you are on
        #expect(run("", f.snapshot, scope: .web).rows.isEmpty)
    }
}

// MARK: - Rule 5: URLs and the fallback rows

@Suite("Rule 5: URLs, Ask Claude, Search Google") struct WebRowTests {
    @Test(arguments: [
        ("https://example.com", "https://example.com"),
        ("http://x", "http://x"),
        ("chrome://settings", "chrome://settings"),
        ("localhost", "http://localhost"),
        ("localhost:3000/api", "http://localhost:3000/api"),
        ("127.0.0.1:8080", "http://127.0.0.1:8080"),
        ("192.168.1.1", "http://192.168.1.1"),
        ("github.com", "https://github.com"),
        ("news.ycombinator.com/item?id=1", "https://news.ycombinator.com/item?id=1"),
        ("tradewinds.school", "https://tradewinds.school"),
        ("example.co.uk:8443/a#b", "https://example.co.uk:8443/a#b"),
    ])
    func urlLike(_ text: String, _ expected: String) {
        #expect(URLText.detect(text)?.absoluteString == expected)
    }

    @Test(arguments: [
        "github", "hello world", "github .com", "Item.swift", "a.b", "999.1.1.1", "1.2.3",
        "localhost:abc", "-bad.com", "lightspeed", "://x", "v0.4", "",
    ])
    func notURLLike(_ text: String) {
        #expect(URLText.detect(text) == nil)
    }

    @Test func urlRowFirstAskAndGoogleLast() {
        let f = Fixture.sketch
        let r = run("github.com", f.snapshot)
        // Open github.com tabs come first (rule 11), then the "Open …" row.
        let open = r.rows.firstIndex { $0.item.id.key == "open" }!
        #expect(r.rows[..<open].allSatisfy { $0.item.kind == .tab && $0.verb == .switchTo })
        #expect(r.rows[open].item.title == "Open github.com")
        #expect(r.rows[open].verb == .open)
        #expect(r.rows[open].item.url?.absoluteString == "https://github.com")
        // With the Web scope there are no tabs, so it is first.
        #expect(run("github.com", f.snapshot, scope: .web).rows.first?.item.title == "Open github.com")
        #expect(r.rows.count > 3)
        #expect(r.rows[r.rows.count - 2].verb == .askClaude)
        #expect(r.rows.last?.verb == .searchGoogle)
    }

    @Test func fallbackRowsAreEncodedAndAlwaysLast() {
        let r = run("  rock & roll #1?  ", Snapshot.empty)
        #expect(r.titles == ["Ask Claude: rock & roll #1?", "Search Google for \u{201C}rock & roll #1?\u{201D}"])
        #expect(r.rows[0].item.url?.absoluteString == "claude://claude.ai/new?q=rock%20%26%20roll%20%231%3F")
        #expect(r.rows[1].item.url?.absoluteString == "https://www.google.com/search?q=rock%20%26%20roll%20%231%3F")
        #expect(r.counts.values.allSatisfy { $0 == 0 })
        #expect(run("   ", Snapshot.empty).rows.isEmpty)
    }

    @Test func chromeModesPutGoogleBeforeClaude() {
        let tab = URL(string: "https://example.com/page")
        for mode in [SummonMode.chromeAddressBar(currentURL: tab), .chromeNewTab] {
            let r = run("zzqx new words", Snapshot.empty, mode: mode)
            #expect(r.rows.map(\.verb) == [Verb.searchGoogle, .askClaude])
            #expect(r.selectedRow?.verb == Verb.searchGoogle)
        }
        // The global hotkey keeps Claude first.
        #expect(run("zzqx new words", Snapshot.empty).rows.first?.verb == Verb.askClaude)
    }
}

// MARK: - Rule 6: Chrome modes

@Suite("Rule 6: Chrome modes") struct ChromeModeTests {
    let f = Fixture.sketch
    let current = URL(string: "https://github.com/lightspeed-app/lightspeed/pull/412")!

    @Test func untouchedAddressBarReloadsFirstThenRecents() {
        let mode = SummonMode.chromeAddressBar(currentURL: current)
        let r = run(current.absoluteString, f.snapshot, mode: mode)
        #expect(r.rows[0].verb == .reload)
        #expect(r.rows[0].item.title == "Reload this tab")
        #expect(r.selectedIndex == 0)
        #expect(Array(r.rows.dropFirst()) == run("", f.snapshot, mode: mode).rows)
        // Once edited it is an ordinary query.
        let edited = run(current.absoluteString + "/files", f.snapshot, mode: mode)
        #expect(edited.rows[0].verb == .goInCurrentTab)
        #expect(edited.rows[0].item.title.hasPrefix("Go to "))
    }

    @Test func historyNeedsTextAndOnlyShowsOutsideChromeInTheWebScope() {
        let isHistory = { (r: ResultRow) in r.item.kind == .history || r.item.kind == .bookmark }
        #expect(run("", f.snapshot, mode: .chromeNewTab).rows.contains(where: isHistory) == false)
        #expect(run("lightspeed", f.snapshot, mode: .chromeNewTab).rows.contains(where: isHistory))
        #expect(run("lightspeed", f.snapshot).rows.contains(where: isHistory) == false)
        #expect(run("lightspeed", f.snapshot, scope: .web).itemRows.allSatisfy(isHistory))
        #expect(run("lightspeed", f.snapshot, scope: .web).itemRows.count > 0)
        #expect(run("lightspeed", f.snapshot).counts[.web]! > 0)  // the chip still shows them
    }

    @Test func webishRowsComeFirstWithinATierInChromeModes() {
        // "lightspeed" is a title prefix of a session, windows, a tab, history and a bookmark.
        let r = run("lightspeed", f.snapshot, mode: .chromeNewTab)
        let prefixRows = r.itemRows.filter { $0.tier == .titlePrefix }
        let kinds = prefixRows.map(\.item.kind)
        let firstOther = kinds.firstIndex { ![.tab, .history, .bookmark, .web].contains($0) }!
        #expect(kinds[..<firstOther].count > 0)
        #expect(kinds[firstOther...].allSatisfy { ![.tab, .history, .bookmark, .web].contains($0) })
        // Global mode orders by recency alone: the Xcode window (MRU 0) is first.
        #expect(run("lightspeed", f.snapshot).itemRows[0].item.kind == .window)
    }

    @Test func verbsInChromeModes() {
        let history = run("swift concurrency", f.snapshot, mode: .chromeAddressBar(currentURL: current))
        #expect(history.itemRows[0].verb == .goInCurrentTab)
        #expect(run("swift concurrency", f.snapshot, mode: .chromeNewTab).itemRows[0].verb == .openInNewTab)
        #expect(run("swift concurrency", f.snapshot, scope: .web).itemRows[0].verb == .open)
        #expect(run("hacker", f.snapshot, mode: .chromeNewTab).itemRows[0].verb == .switchTo)
    }

    @Test func newTabOffersTheOpenTabBeforeOpeningADuplicate() {
        let r = run("news.ycombinator.com", f.snapshot, mode: .chromeNewTab)
        #expect(r.rows[0].verb == .switchToOpenTab)
        #expect(r.rows[0].item.title == "Hacker News")
        // Other open tabs whose address starts with the text follow, then "Open …".
        let open = r.rows.firstIndex { $0.item.id.key == "open" }!
        #expect(r.rows[1..<open].allSatisfy { $0.item.kind == .tab && $0.verb == .switchToOpenTab })
        #expect(r.rows[open].verb == .openInNewTab)
        #expect(r.rows[open].item.title == "Open news.ycombinator.com in new tab")
        #expect(r.rows.filter { $0.item.id == r.rows[0].item.id }.count == 1)  // not repeated below
        #expect(r.selectedIndex == 0)

        // A host with no exact match picks the most recent tab on that host.
        let host = run("https://www.mail.google.com/", f.snapshot, mode: .chromeNewTab)
        #expect(host.rows[0].item.title == "Inbox (3) - andy@lightspeed.app - Gmail")
        // An exact URL wins over a more recent tab on the same host.
        let exact = run("news.ycombinator.com/item?id=46120331", f.snapshot, mode: .chromeNewTab)
        #expect(exact.rows[0].item.title == "Show HN: A keyboard-first window switcher for macOS")
        // A path that no tab has: no switch row.
        #expect(run("news.ycombinator.com/newest", f.snapshot, mode: .chromeNewTab).rows[0].verb == .openInNewTab)
        // The global panel puts the open tab first too.
        let global = run("news.ycombinator.com", f.snapshot)
        #expect(global.rows[0].item.title == "Hacker News")
        #expect(global.rows[0].verb == .switchTo)
    }

    @Test func typingAnAddressListsTheOpenTabsOnItFirst() {
        let elsewhere = URL(string: "https://news.ycombinator.com/")!
        for mode in [SummonMode.global, .chromeNewTab, .chromeAddressBar(currentURL: elsewhere)] {
            let r = run("gmail.com", f.snapshot, mode: mode)
            // Both Gmail tabs (on mail.google.com, where gmail.com redirects), most recent first,
            // then the "Open …" row, then everything else.
            #expect(r.rows[0].item.title == "Inbox (3) - andy@lightspeed.app - Gmail")
            #expect(r.rows[1].item.title == "Inbox (12) - Gmail")
            #expect(r.rows[2].item.id.key == "open")
            #expect(r.selectedIndex == 0)
            #expect(r.rows.filter { $0.item.kind == .tab && $0.item.title.hasSuffix("Gmail") }.count == 2)
        }
        #expect(run("gmail.com", f.snapshot, scope: .web).rows[0].item.id.key == "open")
    }
}

// MARK: - Rule 7: status words

@Suite("Rule 7: status words") struct StatusTests {
    @Test func waitingAndRunningMatchSessionsByStatus() {
        let f = Fixture.sketch
        let waiting = run("waiting", f.snapshot).itemRows
        #expect(Set(waiting.map(\.item.title)) == ["Fix flaky auth test", "Chrome tab enumeration via AppleScript"])
        #expect(waiting.allSatisfy { $0.tier == .keyword })
        let running = run("running", f.snapshot).itemTitles
        #expect(Set(running) == ["Lightspeed launcher design", "Refactor PanelController"])
        // "idle" is not a status word, so idle sessions do not match it.
        #expect(!run("idle", f.snapshot).itemRows.contains { $0.item.kind == .session })
    }
}

// MARK: - Rule 8: counts

@Suite("Rule 8: counts") struct CountTests {
    @Test(arguments: ["", "l", "li", "light", "lightspeed", "fix", "waiting", "gh", "panel", "news.ycombinator.com", "zzz"])
    func countsMatchWhatEachScopeShows(_ text: String) {
        let s = Fixture.sketch.snapshot
        for mode in [SummonMode.global, .chromeNewTab] {
            let counts = run(text, s, mode: mode).counts
            for scope in Scope.allCases {
                let shown = run(text, s, scope: scope, mode: mode, maxRows: 1000)
                #expect(counts[scope] == shown.itemRows.count, "\(text) \(scope) \(mode)")
            }
        }
    }

    @Test func countsIgnoreTheActiveScope() {
        let s = Fixture.sketch.snapshot
        #expect(run("light", s, scope: .apps).counts == run("light", s).counts)
        let c = run("light", s).counts
        #expect(c[.tabs]! > 0 && c[.claude]! > 0 && c[.windows]! > 0)
        #expect(c[.apps] == 0)
    }
}

// MARK: - This-app scope

@Suite("This-app scope") struct ThisAppScopeTests {
    func withApp(_ title: String, _ kind: ItemKind, _ bundleID: String?) -> Item {
        var i = item(title, kind: kind)
        i.bundleID = bundleID
        return i
    }

    @Test func onlyTheSummoningAppsWindowsAndPages() {
        let s = Snapshot(items: [
            withApp("Downloads", .window, "com.apple.finder"),
            withApp("Documents", .window, "com.apple.finder"),
            withApp("Finder", .app, "com.apple.finder"),
            withApp("zsh", .window, "com.apple.Terminal"),
        ])
        let q = Query(text: "", scope: .thisApp, now: now, appBundleID: "com.apple.finder")
        let r = search(q, in: s)
        #expect(Set(r.itemTitles) == ["Downloads", "Documents"])
        #expect(r.counts[.thisApp] == 2)
        let typed = search(Query(text: "doc", scope: .thisApp, now: now, appBundleID: "com.apple.finder"), in: s)
        #expect(typed.itemTitles == ["Documents"])
        // No app named: the scope is empty.
        #expect(run("", s, scope: .thisApp).itemRows.isEmpty)
    }
}
