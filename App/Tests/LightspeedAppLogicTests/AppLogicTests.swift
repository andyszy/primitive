import Foundation
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import Testing

private func item(_ source: SourceID, _ key: String, _ kind: ItemKind, bundleID: String? = nil, url: String? = nil) -> Item {
    Item(id: ItemID(source: source, key: key), kind: kind, title: key, url: url.flatMap(URL.init(string:)), bundleID: bundleID)
}

private func row(_ i: Item, _ verb: Verb = .switchTo) -> ResultRow {
    ResultRow(item: i, tier: nil, titleMatchRanges: [], verb: verb)
}

@Suite struct ActionPlanTests {
    let tab = item(.chrome, "t1", .tab, url: "https://example.com/a")
    let session = item(.claude, "s1", .session)

    @Test func enterActivatesForSwitchResumeOpen() {
        for verb in [Verb.switchTo, .resume, .open, .switchToOpenTab] {
            #expect(ActionPlanner.plan(verb: verb, item: tab, key: .primary, supported: [.activate]) == .perform(.activate))
        }
    }

    @Test func urlVerbsOpenTheItemURL() {
        let web = item(.web, "google", .web, url: "https://www.google.com/search?q=x")
        for verb in [Verb.goInCurrentTab, .openInNewTab, .searchGoogle, .askClaude, .reload] {
            #expect(ActionPlanner.plan(verb: verb, item: web, key: .primary, supported: []) == .openURL(web.url!))
        }
        let noURL = item(.web, "x", .web)
        #expect(ActionPlanner.plan(verb: .searchGoogle, item: noURL, key: .primary, supported: []) == ActionPlan.none)
    }

    @Test func commandEnterPrefersStandalone() {
        #expect(ActionPlanner.plan(verb: .switchTo, item: tab, key: .command, supported: [.activate, .openStandalone]) == .perform(.openStandalone))
        // No standalone: falls back to the alternate verb.
        #expect(ActionPlanner.plan(verb: .resume, item: session, key: .command, supported: [.activate, .revealInNativeNav]) == .perform(.activate))
        #expect(ActionPlanner.plan(verb: .goInCurrentTab, item: tab, key: .command, supported: []) == .openURL(tab.url!))
        #expect(ActionPlanner.alternate(of: .goInCurrentTab) == .openInNewTab)
    }

    @Test func optionEnterRevealsOnlyWhenSupported() {
        #expect(ActionPlanner.plan(verb: .resume, item: session, key: .option, supported: [.activate, .revealInNativeNav]) == .perform(.revealInNativeNav))
        #expect(ActionPlanner.plan(verb: .switchTo, item: tab, key: .option, supported: [.activate]) == ActionPlan.none)
    }

    @Test func footerHintsOnlyWhenTheyDiffer() {
        // Claude session: ⌘↵ would just resume again, so no ⌘↵ hint; ⌥↵ names the app.
        #expect(ActionPlanner.commandLabel(verb: .resume, item: session, supported: [.activate, .revealInNativeNav]) == nil)
        #expect(ActionPlanner.optionLabel(item: session, supported: [.activate, .revealInNativeNav]) == "Show in Claude")
        // Standalone supported: ⌘↵ is "New Window".
        #expect(ActionPlanner.commandLabel(verb: .switchTo, item: tab, supported: [.activate, .openStandalone]) == "New Window")
        #expect(ActionPlanner.optionLabel(item: tab, supported: [.activate, .revealInNativeNav]) == "Show in Chrome")
        // App rows: nothing extra.
        let app = item(.apps, "finder", .app, bundleID: "com.apple.finder")
        #expect(ActionPlanner.commandLabel(verb: .switchTo, item: app, supported: [.activate]) == nil)
        #expect(ActionPlanner.optionLabel(item: app, supported: [.activate]) == nil)
        // A URL verb whose ⌘↵ would open the same URL: no hint until new-tab differs.
        #expect(ActionPlanner.commandLabel(verb: .goInCurrentTab, item: tab, supported: []) == nil)
    }
}

@Suite struct RecentsDedupeTests {
    let xcodeWindow = item(.windows, "1:1", .window, bundleID: "com.apple.dt.Xcode")
    let xcodeApp = item(.apps, "xcode", .app, bundleID: "com.apple.dt.Xcode")
    let safariApp = item(.apps, "safari", .app, bundleID: "com.apple.Safari")
    let chromeWindow = item(.windows, "2:2", .window, bundleID: RecentsDedupe.chromeBundleID)
    let chromeApp = item(.apps, "chrome", .app, bundleID: RecentsDedupe.chromeBundleID)
    let claudeWindow = item(.windows, "3:3", .window, bundleID: RecentsDedupe.claudeBundleID)

    private func ids(_ r: Results) -> [String] { r.rows.map(\.item.id.key) }

    @Test func appHiddenWhenItsWindowIsListed() {
        let r = Results(rows: [row(xcodeWindow), row(xcodeApp), row(safariApp)], counts: [:], selectedIndex: 1)
        let out = RecentsDedupe.apply(r, tabApps: [], hasSessions: false)
        #expect(ids(out) == ["1:1", "safari"])
    }

    @Test func chromeAndClaudeWindowsHiddenOnlyWithTabsOrSessions() {
        // Xcode and Safari hold the two flip rows, which are never hidden.
        let r = Results(rows: [row(xcodeWindow), row(safariApp), row(chromeWindow), row(claudeWindow), row(chromeApp)], counts: [:], selectedIndex: 0)
        // No tabs or sessions: windows stay, so the Chrome app row goes.
        #expect(ids(RecentsDedupe.apply(r, tabApps: [], hasSessions: false)) == ["1:1", "safari", "2:2", "3:3"])
        // Tabs exist: the Chrome window goes, and with it no longer listed, the app row stays.
        #expect(ids(RecentsDedupe.apply(r, tabApps: [RecentsDedupe.chromeBundleID], hasSessions: false)) == ["1:1", "safari", "3:3", "chrome"])
        // Sessions exist: the Claude window goes.
        #expect(ids(RecentsDedupe.apply(r, tabApps: [RecentsDedupe.chromeBundleID], hasSessions: true)) == ["1:1", "safari", "chrome"])
    }

    @Test func flipRowsAreNeverHidden() {
        // You were just in Claude: its window is the flip-back target and must stay.
        let r = Results(rows: [row(xcodeWindow), row(claudeWindow), row(safariApp), row(chromeWindow)], counts: [:], selectedIndex: 1)
        let out = RecentsDedupe.apply(r, tabApps: [RecentsDedupe.chromeBundleID], hasSessions: true)
        #expect(ids(out) == ["1:1", "3:3", "safari"])
        #expect(out.selectedRow?.item.id == claudeWindow.id)
    }

    @Test func selectionFollowsTheSameRow() {
        let r = Results(rows: [row(xcodeApp), row(xcodeWindow), row(safariApp)], counts: [:], selectedIndex: 2)
        let out = RecentsDedupe.apply(r, tabApps: [], hasSessions: false)
        #expect(out.selectedRow?.item.id == safariApp.id)
    }
}

@Suite struct OpenDocumentsTests {
    static let code = "com.microsoft.VSCode"

    func window(_ title: String, _ bundleID: String = code) -> Item {
        Item(id: ItemID(source: .windows, key: "w:" + title), kind: .window, title: title, isOpen: true, bundleID: bundleID)
    }

    func folder(_ title: String, _ bundleID: String = code) -> Item {
        Item(id: ItemID(source: "vscode", key: "/code/" + title), kind: .document, title: title, subtitle: "~/code",
             keywords: ["vscode"], bundleID: bundleID)
    }

    @Test func anOpenFolderFoldsIntoItsWindow() {
        let items = [window("main.swift — lightspeed"), folder("lightspeed"), folder("rabbithole"),
                     window("notes — lightspeed", "com.apple.TextEdit")]
        let out = OpenDocuments.merge(items)
        #expect(out.map(\.id.key) == ["w:main.swift — lightspeed", "/code/rabbithole", "w:notes — lightspeed"])
        #expect(out[0].keywords.contains("~/code") && out[0].keywords.contains("lightspeed"))
        #expect(out[2].keywords.isEmpty)  // another app's window is untouched
    }

    @Test func workspacesAndOneWindowPerFolder() {
        let out = OpenDocuments.merge([window("app (Workspace)"), folder("app"), folder("app")])
        #expect(out.map(\.kind) == [.window, .document])  // the second "app" has no window left
        #expect(OpenDocuments.merge([folder("x")]).count == 1)
    }

    @Test func otherBrowsersTabsHideTheirWindowRows() {
        let arcWindow = item(.windows, "9:9", .window, bundleID: "company.thebrowser.Browser")
        let xcode = item(.windows, "1:1", .window, bundleID: "com.apple.dt.Xcode")
        let safari = item(.apps, "safari", .app, bundleID: "com.apple.Safari")
        let r = Results(rows: [row(xcode), row(safari), row(arcWindow)], counts: [:], selectedIndex: 0)
        #expect(RecentsDedupe.apply(r, tabApps: ["company.thebrowser.Browser"], hasSessions: false).rows.count == 2)
    }
}
