import Foundation
import LightspeedCore
import Testing

@testable import ChromeSource

@Suite struct StateTests {
    func twoProfiles() -> ChromeState {
        var s = ChromeState()
        s.apply(
            Fx.snapshot(
                "work", label: "Work", lastFocusedAt: 2_000,
                tabs: [
                    Fx.tab(1, title: "Docs", url: "https://docs.example.com/a", active: true),
                    Fx.tab(2, index: 1, title: "Mail", url: "https://mail.example.com/"),
                ]), connection: 10, now: Fx.t0)
        s.apply(
            Fx.snapshot(
                "home", label: "Home", lastFocusedAt: 1_000,
                tabs: [Fx.tab(7, title: "News", url: "https://news.example.org/", active: true)]),
            connection: 11, now: Fx.t0)
        // Connection time counts as focus too; make the reported focus times decide.
        return s
    }

    @Test func keepsEachProfileSeparately() {
        let s = twoProfiles()
        #expect(s.connectedProfiles.count == 2)
        #expect(Set(s.connectedProfiles.map(\.label)) == ["Work", "Home"])
        #expect(s.profiles["work"]?.tabs?.tabs.count == 2)
        #expect(s.profile(forConnection: 11) == "home")
    }

    @Test func mostRecentlyFocusedProfileWins() {
        var s = ChromeState()
        let now = Date(timeIntervalSince1970: 1)  // connection time 1000 ms
        s.apply(Fx.snapshot("a", lastFocusedAt: 5_000, tabs: [Fx.tab(1, url: "https://a.test/", active: true)]), connection: 1, now: now)
        s.apply(Fx.snapshot("b", lastFocusedAt: 9_000, tabs: [Fx.tab(2, url: "https://b.test/", active: true)]), connection: 2, now: now)
        #expect(s.mostRecentProfile?.id == "b")
        #expect(s.currentTab()?.tab.url == "https://b.test/")
        s.apply(Fx.snapshot("a", lastFocusedAt: 12_000, tabs: [Fx.tab(1, url: "https://a.test/", active: true)]), connection: 1, now: now)
        #expect(s.mostRecentProfile?.id == "a")
    }

    @Test func currentTabUsesTheFocusedWindowThenTheLastFocusedOne() {
        var s = ChromeState()
        let windows = [ChromeWindow(windowId: 1), ChromeWindow(windowId: 2)]
        let tabs = [
            Fx.tab(1, window: 1, url: "https://one.test/", active: true),
            Fx.tab(2, window: 2, url: "https://two.test/", active: true),
        ]
        s.apply(Fx.snapshot("p", focused: 2, lastFocusedWindow: 2, windows: windows, tabs: tabs), connection: 1)
        #expect(s.currentTab()?.tab.tabId == 2)
        // Chrome in the background: no focused window, but the last focused one is known.
        s.apply(Fx.snapshot("p", focused: nil, lastFocusedWindow: 1, windows: windows, tabs: tabs), connection: 1)
        #expect(s.currentTab()?.tab.tabId == 1)
    }

    @Test func disconnectDropsTabsButKeepsHistoryAndBookmarks() {
        var s = twoProfiles()
        s.apply(Fx.history("work", [("Old", "https://old.example.com/", 100)]), connection: 10)
        s.apply(Fx.bookmarks("work", [("Mark", "https://mark.example.com/")]), connection: 10)
        let dropped = s.disconnect(10)
        #expect(dropped)
        #expect(s.profiles["work"]?.tabs == nil)
        #expect(s.profiles["work"]?.isConnected == false)
        #expect(s.profiles["work"]?.history.count == 1)
        #expect(s.connectedProfiles.map(\.id) == ["home"])
        let items = ChromeItemMapper.items(from: s)
        #expect(items.filter { $0.kind == .tab }.map(\.title) == ["News"])
        #expect(items.contains { $0.kind == .history && $0.title == "Old" })
        #expect(items.contains { $0.kind == .bookmark && $0.title == "Mark" })
        let again = s.disconnect(10)
        #expect(!again)  // closing twice changes nothing
    }

    @Test func aNewConnectionForTheSameProfileReplacesTheOld() {
        var s = ChromeState()
        s.apply(Fx.snapshot("p", tabs: [Fx.tab(1, url: "https://a.test/")]), connection: 1)
        s.apply(Fx.snapshot("p", tabs: [Fx.tab(1, url: "https://a.test/")]), connection: 2)
        // The old host exits after the new one arrived: the profile stays connected.
        let changed = s.disconnect(1)
        #expect(!changed)
        #expect(s.profiles["p"]?.connection == 2)
        #expect(s.profiles["p"]?.tabs != nil)
    }

    @Test func applyReportsWhetherAnythingChanged() {
        var s = ChromeState()
        let m = Fx.snapshot("p", tabs: [Fx.tab(1, url: "https://a.test/")])
        let first = s.apply(m, connection: 1, now: Fx.t0)
        let second = s.apply(m, connection: 1, now: Fx.t0)
        let reply = s.apply(.reply(ChromeReply(id: "x", ok: true)), connection: 1)
        #expect(first && !second && !reply)
    }

    @Test func historyIsDedupedAgainstOpenTabsAndAcrossProfiles() {
        var s = twoProfiles()
        s.apply(
            Fx.history(
                "work",
                [
                    ("Docs", "https://docs.example.com/a", 500),  // open in a tab: dropped
                    ("Shared", "https://shared.example.com/", 100),
                    ("Only work", "https://w.example.com/", 300),
                ]), connection: 10)
        s.apply(
            Fx.history(
                "home",
                [
                    ("Shared newer", "https://shared.example.com/", 900),
                    ("News", "https://news.example.org/", 50),  // open in home's tab: dropped
                ]), connection: 11)
        let history = ChromeItemMapper.items(from: s).filter { $0.kind == .history }
        #expect(history.map(\.title) == ["Shared newer", "Only work"])
        #expect(history.allSatisfy { !$0.isOpen })
        #expect(history[0].lastUsed == Date(timeIntervalSince1970: 0.9))
    }

    @Test func historyCollapsesSameTitleOnOneSite() {
        var s = twoProfiles()
        s.apply(
            Fx.history(
                "work",
                [
                    ("Deck.pptx", "https://x.sharepoint.com/doc?id=1&action=edit", 300),
                    ("Deck.pptx", "https://x.sharepoint.com/doc?id=1&web=1", 700),
                    ("Deck.pptx", "https://other.example.com/deck", 200),  // another site: kept
                    ("Docs", "https://docs.example.com/a?x=1", 800),  // same page as an open tab: dropped
                ]), connection: 10)
        s.apply(Fx.history("home", [("Deck.pptx", "https://x.sharepoint.com/doc?id=1", 100)]), connection: 11)
        let history = ChromeItemMapper.items(from: s).filter { $0.kind == .history }
        #expect(history.map(\.detail) == ["https://x.sharepoint.com/doc?id=1&web=1", "https://other.example.com/deck"])
    }

    @Test func workspaceMailIsFoundAsGmail() {
        var s = twoProfiles()
        s.apply(Fx.history("work", [("Inbox - Example School Mail", "https://mail.google.com/mail/u/1/#inbox", 300)]), connection: 10)
        let mail = ChromeItemMapper.items(from: s).filter { $0.url?.host() == "mail.google.com" }
        #expect(!mail.isEmpty && mail.allSatisfy { $0.keywords.contains("gmail") })
        #expect(ChromeItemMapper.siteAliases(URL(string: "https://docs.google.com/")).isEmpty)
    }

    @Test func visitCountsAreSummedOverProfilesAndCarriedByTabs() {
        var s = twoProfiles()
        s.apply(
            .history(profileInstanceId: "work", profileLabel: nil, items: [
                ChromeHistoryEntry(title: "Docs", url: "https://docs.example.com/a", lastVisitTime: 500, visitCount: 40, typedCount: 9),
                ChromeHistoryEntry(title: "Shared", url: "https://shared.example.com/", lastVisitTime: 100, visitCount: 3, typedCount: 1),
            ]), connection: 10)
        s.apply(
            .history(profileInstanceId: "home", profileLabel: nil, items: [
                ChromeHistoryEntry(title: "Shared", url: "https://shared.example.com/", lastVisitTime: 900, visitCount: 5, typedCount: 2)
            ]), connection: 11)
        let items = ChromeItemMapper.items(from: s)
        let shared = items.first { $0.kind == .history && $0.url?.host() == "shared.example.com" }
        #expect(shared?.visitCount == 8 && shared?.typedCount == 3)
        let docsTab = items.first { $0.kind == .tab && $0.url?.host() == "docs.example.com" }
        #expect(docsTab?.visitCount == 40 && docsTab?.typedCount == 9)
        let mailTab = items.first { $0.kind == .tab && $0.url?.host() == "mail.example.com" }
        #expect(mailTab?.visitCount == nil)
    }

    @Test func historyIsCapped() {
        var s = ChromeState()
        let many = (0..<3500).map { ("t\($0)", "https://h.test/\($0)", Double($0)) }
        s.apply(Fx.history("p", many), connection: 1)
        let history = ChromeItemMapper.items(from: s).filter { $0.kind == .history }
        #expect(history.count == 3000)
        #expect(history.first?.title == "t3499")
    }

    @Test func choosesANormalWindowToRevealInto() {
        var s = ChromeState()
        let windows = [
            ChromeWindow(windowId: 1, type: "normal"), ChromeWindow(windowId: 2, type: "popup"),
            ChromeWindow(windowId: 3, type: "normal"),
        ]
        let tabs = [
            Fx.tab(1, window: 1, url: "https://a.test/", lastAccessed: 10),
            Fx.tab(2, window: 2, url: "https://b.test/", lastAccessed: 99),
            Fx.tab(3, window: 3, url: "https://c.test/", lastAccessed: 50),
        ]
        s.apply(Fx.snapshot("p", windows: windows, tabs: tabs), connection: 1)
        #expect(s.targetNormalWindow(profile: "p", excluding: 2) == 3)
        s.apply(Fx.snapshot("p", lastFocusedWindow: 1, windows: windows, tabs: tabs), connection: 1)
        #expect(s.targetNormalWindow(profile: "p", excluding: 2) == 1)
    }
}
