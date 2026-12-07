import Foundation
import LightspeedAppLogic
import LightspeedCore
import Testing

@Suite struct DispatchTests {
    let tab = Item(id: ItemID(source: .chrome, key: "p1:42"), kind: .tab, title: "Pull request 7",
                   url: URL(string: "https://github.com/x/y/pull/7"), bundleID: "com.google.Chrome")
    let window = Item(id: ItemID(source: .windows, key: "123:456"), kind: .window, title: "Budget.numbers",
                      subtitle: "Numbers", bundleID: "com.apple.Numbers")
    let app = Item(id: ItemID(source: .apps, key: "notes"), kind: .app, title: "Notes", bundleID: "com.apple.Notes")
    let session = Item(id: ItemID(source: .claude, key: "sess-1"), kind: .session, title: "Fix tests")

    @Test func chromeTabPromptStartsWithTheInstructionAndNamesTheTab() {
        let ctx = DispatchContext(chromeTabID: 42, chromeWindowID: 9, chromeProfileLabel: "Work")
        let r = DispatchRequest(target: tab, instruction: "Approve this PR", context: ctx)
        #expect(r.kind == .newSession)
        #expect(r.prompt.hasPrefix("Approve this PR\n\nTarget\n"))
        for line in ["- Chrome tab id: 42", "- Window id: 9", "- URL: https://github.com/x/y/pull/7",
                     "- Title: Pull request 7", "- Chrome profile: Work", "already has open",
                     "1. First, with Claude in Chrome: call tabs_context_mcp with createIfEmpty: true",
                     "moves the user's tab (Chrome tab id 42) into this session's tab group", "up to three times",
                     "If tab id 42 is listed, work on it directly", "different Chrome profile",
                     "2. If it never appears", "Control Chrome tools", "by tab id 42", "else by exact URL, else by title",
                     "3. If neither works, open the same URL in a new tab in your tab group", "say that you worked on a copy",
                     "4. Don't close or navigate the user's tab", "leave it where it is"] {
            #expect(r.prompt.contains(line), "missing: \(line)")
        }
        let p = r.prompt
        let order = ["1. First", "2. If it never", "3. If neither", "4. Don't close"].map { p.range(of: $0)!.lowerBound }
        #expect(order == order.sorted())
        #expect(!p.contains("check each of the others"))
    }

    @Test func appleScriptTabSaysUnknownID() {
        let asTab = Item(id: ItemID(source: .chrome, key: "as:77:3"), kind: .tab, title: "Docs", url: URL(string: "https://example.com"))
        let k = ChromeTabKey.parse(asTab.id.key)
        #expect(k.tabID == nil && k.windowID == 77)
        let r = DispatchRequest(target: asTab, instruction: "Summarise", context: DispatchContext(chromeWindowID: k.windowID))
        #expect(r.prompt.contains("- Chrome tab id: unknown"))
        #expect(r.prompt.contains("- Window id: 77"))
        // No extension tab id: the phase 7 order, Control Chrome first, nothing about adoption.
        #expect(r.prompt.contains("1. If the Control Chrome tools"))
        #expect(r.prompt.contains("by exact URL, else by title (the tab id is unknown)"))
        #expect(r.prompt.contains("2. Otherwise use Claude in Chrome"))
        #expect(!r.prompt.contains("by tab id") && !r.prompt.contains("tabs_context_mcp"))
        let short = DispatchPrompt.compose(target: asTab, instruction: "x", context: DispatchContext(chromeWindowID: 77), compact: true).1
        #expect(short.contains("Control Chrome") && !short.contains("tabs_context_mcp"))
        let ext = ChromeTabKey.parse("abc-def:42")
        #expect(ext.profileID == "abc-def" && ext.tabID == 42)
    }

    @Test func windowAndAppPrompts() {
        let w = DispatchRequest(target: window, instruction: "Total column B", context: DispatchContext(appName: "Numbers", bundleID: "com.apple.Numbers"))
        #expect(w.prompt.hasPrefix("Total column B\n\nTarget\n"))
        #expect(w.prompt.contains("- App: Numbers") && w.prompt.contains("- Bundle id: com.apple.Numbers"))
        #expect(w.prompt.contains("- Window title: Budget.numbers") && w.prompt.contains("computer control"))
        let a = DispatchRequest(target: app, instruction: "New note", context: DispatchContext())
        #expect(a.prompt == "New note\n\nTarget\n- App: Notes\n- Bundle id: com.apple.Notes")
    }

    @Test func sessionIsAFollowUpWithJustTheInstruction() {
        let r = DispatchRequest(target: session, instruction: "Also update the README", context: DispatchContext())
        #expect(r.kind == .followUp(sessionId: "sess-1"))
        #expect(r.prompt == "Also update the README")
    }

    @Test func onlyTabsWindowsAndAppsTakeInstructions() {
        #expect([tab, window, app].allSatisfy(Instructable.accepts))
        #expect(!Instructable.accepts(session))
        let web = Item(id: ItemID(source: .web, key: "google"), kind: .web, title: "Search")
        let hist = Item(id: ItemID(source: .chrome, key: "h:x"), kind: .history, title: "x")
        #expect(!Instructable.accepts(web) && !Instructable.accepts(hist))
    }

    @Test func appLinkCarriesThePromptWithoutFolder() throws {
        let r = DispatchRequest(target: tab, instruction: "Approve this PR & merge", context: DispatchContext(chromeTabID: 42))
        let (url, prompt, compacted) = ClaudeAppLink.url(for: r)
        #expect(!compacted && prompt == r.prompt)
        #expect(url.absoluteString.hasPrefix("claude://code/new?q=Approve%20this%20PR%20%26%20merge%0A%0ATarget"))
        #expect(!url.absoluteString.contains("folder="))
        let q = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value)
        #expect(q == r.prompt)
    }

    @Test func longPromptShortensGuidanceNeverTheInstruction() throws {
        // Long enough that instruction + full guidance overflows, but instruction + compact fits.
        // Sized so instruction + full guidance overflows the cap but instruction + compact fits.
        let ctx = DispatchContext(chromeTabID: 42)
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!.count }
        let fullG = enc(DispatchRequest(target: tab, instruction: "", context: ctx).prompt)
        let compactG = enc(DispatchPrompt.compose(target: tab, instruction: "", context: ctx, compact: true).1)
        #expect(compactG < fullG)
        let room = ClaudeAppLink.maxEncodedQuery - (fullG + compactG) / 2
        let instruction = String(repeating: "word ", count: room / enc("word "))
        let r = DispatchRequest(target: tab, instruction: instruction, context: DispatchContext(chromeTabID: 42))
        let (url, prompt, compacted) = ClaudeAppLink.url(for: r)
        #expect(compacted)
        #expect(prompt.hasPrefix(instruction))
        #expect(prompt.count < r.prompt.count && prompt.contains("Chrome tab id 42"))
        #expect(prompt.contains("tabs_context_mcp") && prompt.contains("createIfEmpty: true") && prompt.contains("tab 42"))
        #expect(prompt.contains("Control Chrome") && prompt.contains("work on the copy") && prompt.contains("Don't close or navigate"))
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)!.percentEncodedQuery!.count <= ClaudeAppLink.maxEncodedQuery + 2)
        let q = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value)
        #expect(q == prompt)
    }

    @Test func composerMatchesOnlyOurPrompt() {
        let prompt = "Fix the header\n\nTarget\n- App: Finder"
        #expect(ComposerMatch.matches(composer: "Fix the header\nTarget\n- App: Finder", prompt: prompt))
        #expect(ComposerMatch.matches(composer: prompt + " and more", prompt: prompt))
        #expect(!ComposerMatch.matches(composer: "", prompt: prompt))
        #expect(!ComposerMatch.matches(composer: "Something the user was typing", prompt: prompt))
        #expect(!ComposerMatch.matches(composer: "anything", prompt: "  "))
    }

    @Test func storeKeepsNewestFirstOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DispatchStore(directory: dir)
        let a = DispatchRequest(target: app, instruction: "one", context: DispatchContext())
        let b = DispatchRequest(target: session, instruction: "two", context: DispatchContext())
        try store.record(a)
        try store.record(b)
        #expect(store.all.map(\.instruction) == ["two", "one"])
        #expect(DispatchStore(directory: dir).all.map(\.instruction) == ["two", "one"])
    }
}
