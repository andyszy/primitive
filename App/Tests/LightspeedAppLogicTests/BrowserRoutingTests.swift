import Foundation
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import Testing

@Suite struct BrowserRoutingTests {
    let web = URL(string: "https://example.com/a")!
    let page = PageOrigin.lightspeedPage("p1")

    func route(
        _ url: URL? = nil, verb: Verb = .open, key: ActKey = .primary, mode: SummonMode = .global,
        engine: BrowserEngine, origin: PageOrigin = .elsewhere, chrome: Bool = true, connected: Bool = true
    ) -> URLRoute {
        BrowserRouting.route(url ?? web, verb: verb, key: key, mode: mode, engine: engine, origin: origin,
                             chromeAvailable: chrome, chromeConnected: connected)
    }

    @Test func engineDefaultsToChrome() {
        #expect(BrowserEngine(defaultsValue: nil) == .chrome)
        #expect(BrowserEngine(defaultsValue: "chrome") == .chrome)
        #expect(BrowserEngine(defaultsValue: "nonsense") == .chrome)
        #expect(BrowserEngine(defaultsValue: "lightspeed") == .lightspeed)
    }

    @Test func releaseBuildsAlwaysUseChrome() {
        #expect(BrowserEngine(defaultsValue: "lightspeed", builtInAllowed: false) == .chrome)
        #expect(BrowserEngine(defaultsValue: nil, builtInAllowed: false) == .chrome)
        #expect(BrowserEngine(defaultsValue: "lightspeed", builtInAllowed: true) == .lightspeed)
    }

    // MARK: engine = chrome: exactly the old behaviour

    @Test func chromeEngineMatchesTheOldRouting() {
        #expect(route(engine: .chrome) == .chromeNewTab)
        #expect(route(engine: .chrome, connected: false) == .system)
        #expect(route(mode: .chromeNewTab, engine: .chrome, connected: false) == .chromeNewTab)
        #expect(route(engine: .chrome, chrome: false) == .system)
        let bar = SummonMode.chromeAddressBar(currentURL: web)
        #expect(route(verb: .goInCurrentTab, mode: bar, engine: .chrome) == .chromeCurrentTab)
        #expect(route(verb: .reload, mode: bar, engine: .chrome) == .chromeCurrentTab)
        #expect(route(verb: .goInCurrentTab, key: .command, mode: bar, engine: .chrome) == .chromeNewTab)
        #expect(route(verb: .searchGoogle, mode: bar, engine: .chrome) == .chromeNewTab)
    }

    @Test func nonWebURLsAlwaysGoToTheSystem() {
        let claude = URL(string: "claude://claude.ai/new?q=x")!
        let file = URL(fileURLWithPath: "/tmp/x.html")
        for engine in BrowserEngine.allCases {
            #expect(route(claude, verb: .askClaude, engine: engine) == .system)
            #expect(route(file, engine: engine, origin: page) == .system)
            // …except Reload / Go on a local page from that page, which stays in the page.
            let bar = SummonMode.chromeAddressBar(currentURL: file)
            #expect(route(file, verb: .reload, mode: bar, engine: engine, origin: page) == .lightspeedNavigate(pageID: "p1"))
            #expect(route(file, verb: .reload, mode: bar, engine: engine) == .system)
        }
    }

    // MARK: engine = lightspeed

    @Test func lightspeedEngineOpensNewPages() {
        #expect(route(engine: .lightspeed) == .lightspeedNewPage)
        #expect(route(verb: .searchGoogle, engine: .lightspeed) == .lightspeedNewPage)
        #expect(route(engine: .lightspeed, chrome: false) == .lightspeedNewPage)
        #expect(route(engine: .lightspeed, connected: false) == .lightspeedNewPage)
        // ⌘T in Chrome: a new Lightspeed page too.
        #expect(route(verb: .openInNewTab, mode: .chromeNewTab, engine: .lightspeed) == .lightspeedNewPage)
    }

    @Test func lightspeedEngineStillLoadsChromesCurrentTabFromChromesCommandL() {
        let bar = SummonMode.chromeAddressBar(currentURL: web)
        #expect(route(verb: .goInCurrentTab, mode: bar, engine: .lightspeed) == .chromeCurrentTab)
        #expect(route(verb: .goInCurrentTab, key: .command, mode: bar, engine: .lightspeed) == .lightspeedNewPage)
        #expect(route(verb: .goInCurrentTab, mode: bar, engine: .lightspeed, chrome: false) == .lightspeedNewPage)
    }

    // MARK: from a Lightspeed page (either engine)

    @Test func fromAPageCommandLNavigatesThatPage() {
        let bar = SummonMode.chromeAddressBar(currentURL: web)
        for engine in BrowserEngine.allCases {
            #expect(route(verb: .goInCurrentTab, mode: bar, engine: engine, origin: page) == .lightspeedNavigate(pageID: "p1"))
            #expect(route(verb: .reload, mode: bar, engine: engine, origin: page) == .lightspeedNavigate(pageID: "p1"))
            #expect(route(verb: .goInCurrentTab, key: .command, mode: bar, engine: engine, origin: page) == .lightspeedNewPage)
            #expect(route(verb: .openInNewTab, mode: .chromeNewTab, engine: engine, origin: page) == .lightspeedNewPage)
            #expect(route(verb: .goInCurrentTab, mode: bar, engine: engine, origin: page, chrome: false) == .lightspeedNavigate(pageID: "p1"))
        }
    }

    @Test func routeFlags() {
        #expect(URLRoute.lightspeedNewPage.opensInLightspeed && !URLRoute.lightspeedNewPage.opensInChrome)
        #expect(URLRoute.lightspeedNavigate(pageID: "x").opensInLightspeed)
        #expect(URLRoute.chromeCurrentTab.opensInChrome && URLRoute.chromeNewTab.opensInChrome)
        #expect(!URLRoute.system.opensInChrome && !URLRoute.system.opensInLightspeed)
    }

    // MARK: history and bookmarks

    @Test func historyAndBookmarksOpenTheirURLWhenGoingToLightspeed() {
        let h = Item(id: ItemID(source: .chrome, key: "h1"), kind: .history, title: "A", url: web)
        let b = Item(id: ItemID(source: .chrome, key: "b1"), kind: .bookmark, title: "B", url: web)
        let tab = Item(id: ItemID(source: .chrome, key: "p:1"), kind: .tab, title: "T", url: web)
        for item in [h, b] {
            #expect(BrowserRouting.adjust(.perform(.activate), item: item, engine: .lightspeed, origin: .elsewhere) == .openURL(web))
            #expect(BrowserRouting.adjust(.perform(.openStandalone), item: item, engine: .lightspeed, origin: .elsewhere) == .openURL(web))
            #expect(BrowserRouting.adjust(.perform(.activate), item: item, engine: .chrome, origin: page) == .openURL(web))
            #expect(BrowserRouting.adjust(.perform(.activate), item: item, engine: .chrome, origin: .elsewhere) == .perform(.activate))
            #expect(BrowserRouting.adjust(.perform(.revealInNativeNav), item: item, engine: .lightspeed, origin: .elsewhere) == .perform(.revealInNativeNav))
        }
        // The "Open <url>" row (verb .open → .activate) goes to Lightspeed too, and only then.
        let open = search(Query(text: "https://example.com/a", scope: .all, mode: .global, now: Date(), maxRows: 10), in: .empty)
            .rows.first { $0.item.id.source == .web && $0.item.id.key == "open" }!
        let p = ActionPlanner.plan(verb: open.verb, item: open.item, key: .primary, supported: [])
        #expect(p == .perform(.activate))
        #expect(BrowserRouting.adjust(p, item: open.item, engine: .lightspeed, origin: .elsewhere) == .openURL(web))
        #expect(BrowserRouting.adjust(p, item: open.item, engine: .chrome, origin: .elsewhere) == p)
        // Chrome tab rows still switch to the Chrome tab.
        #expect(BrowserRouting.adjust(.perform(.activate), item: tab, engine: .lightspeed, origin: page) == .perform(.activate))
    }

    // MARK: labels

    func rows(_ text: String, mode: SummonMode) -> [ResultRow] {
        search(Query(text: text, scope: .all, mode: mode, now: Date(), maxRows: 10), in: .empty).rows
    }

    func synthetic(_ rows: [ResultRow], _ key: String) -> Item? {
        rows.first { $0.item.id.source == .web && $0.item.id.key == key }?.item
    }

    @Test func chromeEngineLeavesLabelsAlone() {
        for mode in [SummonMode.global, .chromeNewTab, .chromeAddressBar(currentURL: web)] {
            let r = rows("example.org", mode: mode)
            #expect(BrowserRouting.relabel(r, mode: mode, engine: .chrome, origin: .elsewhere) == r)
        }
    }

    @Test func lightspeedEngineNamesLightspeed() {
        let g = BrowserRouting.relabel(rows("example.org", mode: .global), mode: .global, engine: .lightspeed, origin: .elsewhere)
        #expect(synthetic(g, "open")?.subtitle == "in Lightspeed")
        #expect(synthetic(g, "google")?.subtitle == "google.com")
        let t = BrowserRouting.relabel(rows("example.org", mode: .chromeNewTab), mode: .chromeNewTab, engine: .lightspeed, origin: .elsewhere)
        #expect(synthetic(t, "open")?.subtitle == "new Lightspeed page")
        #expect(synthetic(t, "open")?.title == "Open example.org in a new page")
        #expect(synthetic(t, "google")?.subtitle == "in a new Lightspeed page")
        // ⌘L from Chrome still means Chrome's tab.
        let bar = SummonMode.chromeAddressBar(currentURL: web)
        let l = BrowserRouting.relabel(rows("example.org", mode: bar), mode: bar, engine: .lightspeed, origin: .elsewhere)
        #expect(synthetic(l, "open")?.subtitle == "in the current tab")
    }

    @Test func fromAPageTheCurrentTabIsThePage() {
        let bar = SummonMode.chromeAddressBar(currentURL: web)
        let l = BrowserRouting.relabel(rows("example.org", mode: bar), mode: bar, engine: .chrome, origin: page)
        #expect(synthetic(l, "open")?.subtitle == "in this page")
        #expect(synthetic(l, "google")?.subtitle == "in this page")
        let reload = search(Query(text: web.absoluteString, scope: .all, mode: bar, now: Date(), maxRows: 10), in: .empty).rows
        #expect(synthetic(BrowserRouting.relabel(reload, mode: bar, engine: .chrome, origin: page), "reload")?.title == "Reload this page")
        #expect(synthetic(BrowserRouting.relabel(reload, mode: bar, engine: .lightspeed, origin: .elsewhere), "reload")?.title == "Reload this tab")
        let ask = rows("example.org", mode: bar).first { $0.item.id.key == "ask" }
        #expect(BrowserRouting.relabel([ask!], mode: bar, engine: .chrome, origin: page) == [ask!])
    }

    // MARK: session restore

    @Test func onlyWebAndFilePagesAreRestored() {
        let pages = [SavedPage(url: "https://example.com"), SavedPage(url: "about:blank"), SavedPage(url: "data:text/html,hi"),
                     SavedPage(url: "file:///tmp/x.html", frame: "{{0, 0}, {800, 600}}"), SavedPage(url: "")]
        #expect(SavedPage.restorable(pages).map(\.url) == ["https://example.com", "file:///tmp/x.html"])
        let data = try! JSONEncoder().encode(pages)
        #expect(try! JSONDecoder().decode([SavedPage].self, from: data) == pages)
    }

    // MARK: ⇥ instruct on a Lightspeed page

    let lsPage = Item(id: ItemID(source: .browser, key: "p1"), kind: .tab, title: "Example Domain",
                      badge: "Lightspeed", url: URL(string: "https://example.com/"), bundleID: "dev.lightspeed.app")

    @Test func lightspeedPagesTakeInstructions() {
        #expect(Instructable.accepts(lsPage))
    }

    @Test func lightspeedPagePromptSaysClaudeCannotReachItAndToUseACopy() {
        let r = DispatchRequest(target: lsPage, instruction: "Summarise this page", context: DispatchContext())
        #expect(r.kind == .newSession)
        let p = r.prompt
        #expect(p.hasPrefix("Summarise this page\n\nTarget\n"))
        for line in ["- URL: https://example.com/", "- Title: Example Domain", "Lightspeed's built-in browser",
                     "which Claude can't control yet", "isn't one of their Chrome tabs",
                     "open the same URL in a new tab with Claude in Chrome", "work on that copy",
                     "sign-in state may differ", "say that you worked on a copy"] {
            #expect(p.contains(line), "missing: \(line)")
        }
        // None of the Chrome-tab machinery.
        for absent in ["tabs_context_mcp", "Chrome tab id", "Control Chrome", "tab group", "Lightspeed moves"] {
            #expect(!p.contains(absent), "unexpected: \(absent)")
        }
    }

    @Test func compactLightspeedPagePromptKeepsTheEssentials() {
        let (_, p) = DispatchPrompt.compose(target: lsPage, instruction: "Do it", context: DispatchContext(), compact: true)
        #expect(p.hasPrefix("Do it\n\n"))
        #expect(p.contains("Lightspeed's built-in browser"))
        #expect(p.contains("URL: https://example.com/"))
        #expect(p.contains("Claude in Chrome"))
        #expect(p.contains("sign-in state may differ"))
        #expect(!p.contains("tabs_context_mcp"))
        let full = DispatchRequest(target: lsPage, instruction: "Do it", context: DispatchContext()).prompt
        #expect(p.count < full.count)
    }

    @Test func chromeTabsStillGetTheChromePrompt() {
        let tab = Item(id: ItemID(source: .chrome, key: "p1:42"), kind: .tab, title: "T", url: web)
        let r = DispatchRequest(target: tab, instruction: "x", context: DispatchContext(chromeTabID: 42))
        #expect(r.prompt.contains("tabs_context_mcp"))
        #expect(!r.prompt.contains("built-in browser"))
    }
}
