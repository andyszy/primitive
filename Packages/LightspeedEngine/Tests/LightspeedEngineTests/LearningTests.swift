import Foundation
import LightspeedCore
import Testing

@testable import LightspeedEngine

/// A small launcher: Claude and Calculator are recent apps; Calendar is a Chrome site.
private struct Desk {
    var claude = Item(id: ItemID(source: .apps, key: "/Applications/Claude.app"), kind: .app, title: "Claude",
                      lastUsed: minutesAgo(2), isOpen: true)
    var calculator = Item(id: ItemID(source: .apps, key: "/Applications/Calculator.app"), kind: .app,
                          title: "Calculator", lastUsed: minutesAgo(30), isOpen: false)
    var notes = item("Team calendar notes", kind: .window, lastUsed: minutesAgo(10))
    var calendar = page("Google Calendar - Week of 7 December", "https://calendar.google.com/calendar/u/0/r/week/2026/12/7",
                        kind: .history, visited: 600)
    var calendarRoot = page("Google Calendar", "https://calendar.google.com/calendar/u/0/r", kind: .history, visited: 900)

    var items: [Item] { [claude, calculator, notes, calendar, calendarRoot] }
    var snapshot: Snapshot { Snapshot(items: items, mru: [claude.id, notes.id, calculator.id]) }

    /// Gives the Calendar site `typed` typed visits and `visits` visits in all.
    mutating func calendarCounts(visits: Int, typed: Int) {
        calendarRoot.visitCount = visits
        calendarRoot.typedCount = typed
    }
}

private func page(_ title: String, _ url: String, kind: ItemKind, visited: Double, visits: Int? = nil,
                  typed: Int? = nil) -> Item
{
    Item(id: ItemID(source: .chrome, key: (kind == .tab ? "t:" : "h:") + url), kind: kind, title: title,
         subtitle: URL(string: url)?.host(), url: URL(string: url), lastUsed: minutesAgo(visited),
         isOpen: kind == .tab, visitCount: visits, typedCount: typed)
}

private func run(_ text: String, _ s: Snapshot, _ memory: PickMemory, scope: Scope = .all,
                 mode: SummonMode = .global, at time: Date = now) -> Results
{
    search(Query(text: text, scope: scope, mode: mode, now: time, learned: memory.scores(for: text, now: time)), in: s)
}

@Suite("Rule 21: learned picks") struct PickTests {
    @Test func withoutPicksTheOrderIsTodays() {
        let d = Desk()
        #expect(run("cal", d.snapshot, PickMemory()).itemTitles == ["Calculator", "Team calendar notes"])
        #expect(run("c", d.snapshot, PickMemory()).itemTitles == ["Claude", "Calculator", "Team calendar notes"])
    }

    @Test func onePickForCalLiftsCalendarForCalAndC() {
        let d = Desk()
        var m = PickMemory()
        m.record(text: "cal", item: d.calendarRoot, now: now)
        #expect(run("cal", d.snapshot, m).itemTitles.first == "Google Calendar")
        #expect(run("ca", d.snapshot, m).itemTitles.first == "Google Calendar")
        #expect(run("c", d.snapshot, m).itemTitles.first == "Google Calendar")
        // One row per site in the global panel.
        #expect(run("cal", d.snapshot, m).itemTitles.filter { $0.hasPrefix("Google Calendar") }.count == 1)
        // Typing past what was picked falls back to the usual order.
        #expect(run("calc", d.snapshot, m).itemTitles.first == "Calculator")
    }

    @Test func aStrongerPickForTheShortTextWins() {
        let d = Desk()
        var m = PickMemory()
        m.record(text: "cal", item: d.calendarRoot, now: now)
        m.record(text: "c", item: d.claude, now: now)
        #expect(run("c", d.snapshot, m).itemTitles.first == "Claude")
        #expect(run("cal", d.snapshot, m).itemTitles.first == "Google Calendar")
    }

    @Test func morePicksWin() {
        let d = Desk()
        var m = PickMemory()
        m.record(text: "ca", item: d.calendarRoot, now: now)
        m.record(text: "ca", item: d.calculator, now: now)
        m.record(text: "ca", item: d.calculator, now: now)
        #expect(run("ca", d.snapshot, m).itemTitles.prefix(2) == ["Calculator", "Google Calendar"])
    }

    @Test func aTabPickLiftsTheSitesHistoryAndBack() {
        var d = Desk()
        let tab = page("Google Calendar - Week of 30 November", "https://calendar.google.com/calendar/u/0/r/week/2026/11/30",
                       kind: .tab, visited: 5)
        var m = PickMemory()
        m.record(text: "cal", item: tab, now: now)
        // The tab is gone; the site's root page in history takes the pick.
        #expect(run("cal", d.snapshot, m).itemTitles.first == "Google Calendar")
        // And a history pick lifts an open tab of the same page.
        d.calendar = page("Google Calendar - Week of 7 December", "https://calendar.google.com/calendar/u/0/r/week/2026/12/7",
                          kind: .tab, visited: 1)
        var m2 = PickMemory()
        m2.record(text: "cal", item: page("x", "https://calendar.google.com/calendar/u/0/r/week/2026/12/7?tab=mc",
                                          kind: .history, visited: 1), now: now)
        let rows = run("cal", d.snapshot, m2).itemRows
        #expect(rows.first?.item.kind == .tab && rows.first?.item.title.hasPrefix("Google Calendar") == true)
    }

    @Test func aPickedRowMustStillMatch() {
        let d = Desk()
        var m = PickMemory()
        m.record(text: "zz", item: d.calculator, now: now)
        #expect(m.scores(for: "zz", now: now)[LearnKey.item(d.calculator)] > 0)
        #expect(run("zz", d.snapshot, m).itemTitles.isEmpty)
    }

    @Test func aPickBeatsTheOneCharacterRule() {
        // "u" is only a substring of "Calculator", which one character normally ignores.
        let d = Desk()
        #expect(!run("u", d.snapshot, PickMemory()).itemTitles.contains("Calculator"))
        var m = PickMemory()
        m.record(text: "u", item: d.calculator, now: now)
        #expect(run("u", d.snapshot, m).itemTitles.first == "Calculator")
    }

    @Test func textIsFoldedAndPicksSurviveCaseAndSpaces() {
        let d = Desk()
        var m = PickMemory()
        m.record(text: "  Cál ", item: d.calculator, now: now)
        #expect(m.scores(for: "cal", now: now)[LearnKey.item(d.calculator)] == 1)
        #expect(m.scores(for: "c", now: now)[LearnKey.item(d.calculator)] == 0.5)
    }

    @Test func picksDecayWithAHalfLifeOfTwoWeeks() {
        let d = Desk()
        var m = PickMemory()
        m.record(text: "cal", item: d.calendarRoot, now: now)
        let key = LearnKey.item(d.calendarRoot)
        let later = now.addingTimeInterval(PickMemory.halfLife)
        #expect(abs(m.scores(for: "cal", now: later)[key] - 0.5) < 1e-9)
        // A fresh pick of Calculator outranks a stale pick of Calendar.
        m.record(text: "cal", item: d.calculator, now: later)
        #expect(run("cal", d.snapshot, m, at: later).itemTitles.first == "Calculator")
        // Long after, everything is forgotten and pruned.
        let muchLater = later.addingTimeInterval(PickMemory.halfLife * 20)
        #expect(m.scores(for: "cal", now: muchLater).isEmpty)
        m.prune(now: muchLater)
        #expect(m.isEmpty)
    }

    @Test func memoryIsCapped() {
        var m = PickMemory()
        for n in 0..<(PickMemory.maxTexts + 50) {
            m.record(text: "q\(n)", keys: [("k", 1)], now: now.addingTimeInterval(Double(n)))
        }
        m.prune(now: now.addingTimeInterval(1e5))
        #expect(m.picks.count <= PickMemory.maxTexts)
        var many = PickMemory()
        for n in 0..<(PickMemory.maxKeysPerText + 5) { many.record(text: "x", keys: [("k\(n)", 1)], now: now) }
        #expect(many.picks["x"]!.count == PickMemory.maxKeysPerText)
    }

    @Test func memoryRoundTripsThroughJSON() throws {
        let d = Desk()
        var m = PickMemory()
        m.record(text: "cal", item: d.calendarRoot, now: now)
        m.record(text: "c", item: d.claude, now: now)
        let back = try JSONDecoder().decode(PickMemory.self, from: JSONEncoder().encode(m))
        #expect(back == m)
        #expect(back.scores(for: "c", now: now) == m.scores(for: "c", now: now))
    }
}

@Suite("Rule 22–23: busy sites") struct SitePriorTests {
    @Test func aHeavilyTypedSiteBeatsATitlePrefixApp() {
        var d = Desk()
        d.calendarCounts(visits: 300, typed: 40)
        let titles = run("cal", d.snapshot, PickMemory()).itemTitles
        #expect(titles.first == "Google Calendar")
        #expect(titles.filter { $0.hasPrefix("Google Calendar") }.count == 1)
        #expect(run("c", d.snapshot, PickMemory()).itemTitles.first == "Google Calendar")
    }

    @Test func twentyTypedVisitsAreEnough() {
        #expect(SitePrior.score(visits: 20, typed: 20) >= SitePrior.heavy)
        #expect(SitePrior.score(visits: 2000, typed: 0) < SitePrior.heavy)
    }

    @Test func aLowCountSiteDoesNotBeatCalculator() {
        var d = Desk()
        d.calendarCounts(visits: 10, typed: 2)
        let titles = run("cal", d.snapshot, PickMemory()).itemTitles
        #expect(titles == ["Calculator", "Team calendar notes"])
    }

    @Test func aMediumSiteSitsBetweenTitleAndWordPrefix() {
        var d = Desk()
        d.calendarCounts(visits: 40, typed: 5)
        #expect(run("cal", d.snapshot, PickMemory()).itemTitles == ["Calculator", "Google Calendar", "Team calendar notes"])
    }

    @Test func picksBeatTheWarmStart() {
        var d = Desk()
        d.calendarCounts(visits: 300, typed: 40)
        var m = PickMemory()
        m.record(text: "cal", item: d.calculator, now: now)
        #expect(run("cal", d.snapshot, m).itemTitles.first == "Calculator")
    }

    @Test func atMostThreeSitesGetIntoTheGlobalPanel() {
        var items: [Item] = []
        for n in 0..<6 {
            items.append(page("Go site \(n)", "https://go\(n).example.com/", kind: .history, visited: Double(n),
                              visits: 100, typed: 50))
            items.append(page("Go site \(n) deep page", "https://go\(n).example.com/a/b", kind: .history, visited: 0))
        }
        let s = Snapshot(items: items)
        let global = run("go", s, PickMemory()).itemTitles
        #expect(global.count == maxAdmittedSites)
        #expect(global.allSatisfy { !$0.hasSuffix("deep page") })
        // The Web scope and Chrome keep showing every page.
        #expect(run("go", s, PickMemory(), scope: .web).itemTitles.count == 12)
        #expect(run("go", s, PickMemory(), mode: .chromeNewTab).itemTitles.count == 12)
        #expect(run("go", s, PickMemory()).counts[.all] == maxAdmittedSites)
    }

    @Test func anOpenTabSpeaksForItsSite() {
        var d = Desk()
        d.calendarCounts(visits: 300, typed: 40)
        let tab = page("Google Calendar - Today", "https://calendar.google.com/calendar/u/0/r/day", kind: .tab, visited: 3)
        let s = Snapshot(items: d.items + [tab], mru: [d.claude.id])
        let rows = run("cal", s, PickMemory()).itemRows
        #expect(rows.first?.item.id == tab.id)
        #expect(rows.filter { $0.item.subtitle == "calendar.google.com" }.count == 1)
    }
}
