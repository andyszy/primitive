import Foundation
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import Testing

@Suite struct ClaudeModesTests {
    private func session(_ key: String, _ title: String, _ ago: TimeInterval, folder: String = "~/code/x") -> Item {
        Item(id: ItemID(source: .claude, key: key), kind: .session, title: title, subtitle: folder,
             lastUsed: Date(timeIntervalSinceNow: -ago))
    }

    @Test func newSessionURLs() {
        #expect(ClaudeModes.newSessionURL(text: "", folder: nil).absoluteString == "claude://code/new")
        #expect(ClaudeModes.newSessionURL(text: "fix the a&b test", folder: nil).absoluteString
                == "claude://code/new?q=fix%20the%20a%26b%20test")
        #expect(ClaudeModes.newSessionURL(text: "hi", folder: "/Users/me/code/x").absoluteString
                == "claude://code/new?q=hi&folder=%2FUsers%2Fme%2Fcode%2Fx")
        #expect(ClaudeModes.askURL(text: "why?").absoluteString == "claude://claude.ai/new?q=why%3F")
    }

    @Test func newSessionRowsComeFirst() {
        let match = ResultRow(item: session("s1", "Fix tests", 60), tier: nil, titleMatchRanges: [], verb: .resume)
        let engineAsk = ResultRow(
            item: Item(id: ItemID(source: .web, key: "ask"), kind: .web, title: "Ask Claude: fix"), tier: nil,
            titleMatchRanges: [], verb: .askClaude)
        let engine = Results(rows: [match, engineAsk], counts: [:], selectedIndex: 0)
        let r = ClaudeModes.newSessionResults(engine, text: "fix", folder: nil)
        #expect(r.rows.map(\.item.title) == ["New Claude session: fix", "Ask Claude: fix", "Fix tests"])
        #expect(r.selectedIndex == 0)
        let empty = ClaudeModes.newSessionResults(Results(rows: [match], counts: [:], selectedIndex: 0), text: "", folder: nil)
        #expect(empty.rows.count == 1 && empty.rows[0].item.url?.absoluteString == "claude://code/new")
    }

    @Test func currentSessionByWindowTitleElseMostRecent() {
        let a = session("a", "Alpha", 600), b = session("b", "Beta", 10)
        #expect(ClaudeModes.currentSession(windowTitle: "Alpha", sessions: [a, b])?.item.id == a.id)
        #expect(ClaudeModes.currentSession(windowTitle: "Alpha", sessions: [a, b])?.exact == true)
        let fallback = ClaudeModes.currentSession(windowTitle: "Claude", sessions: [a, b])
        #expect(fallback?.item.id == b.id && fallback?.exact == false)
        #expect(ClaudeModes.folder(of: a) == ("~/code/x" as NSString).expandingTildeInPath)
    }

    @Test func takeoverTable() {
        #expect(TakeoverApp.app(for: "com.anthropic.claudefordesktop")?.defaultOn == true)
        #expect(TakeoverApp.app(for: "com.google.Chrome")?.defaultOn == false)
        #expect(TakeoverApp.claude.defaultsKey == "takeover.com.anthropic.claudefordesktop")
        #expect(TakeoverApp.app(for: "com.apple.finder")?.kind == .plain)
        #expect(TakeoverApp.app(for: "com.apple.Terminal")?.defaultOn == true)
        #expect(TakeoverApp.app(for: "com.apple.Safari") == nil)
        #expect(TakeoverApp.finder.menuTitle == "Take over ⌘L / ⌘T / ⇧⌘A in Finder")
    }

    @Test func takeoverResolves() {
        let off: (TakeoverApp) -> Bool = { _ in false }
        // Every app on: any app but Lightspeed, listed apps keep their own kind.
        #expect(TakeoverApp.resolve(bundleID: "com.apple.Preview", name: "Preview", everywhere: true, isEnabled: off)?.kind == .plain)
        #expect(TakeoverApp.resolve(bundleID: "com.google.Chrome", name: "Google Chrome", everywhere: true, isEnabled: off) == .chrome)
        #expect(TakeoverApp.resolve(bundleID: "dev.lightspeed.app", name: "Lightspeed", everywhere: true, isEnabled: off) == nil)
        #expect(TakeoverApp.resolve(bundleID: nil, name: nil, everywhere: true, isEnabled: off) == nil)
        // Every app off: only listed apps whose own switch is on.
        #expect(TakeoverApp.resolve(bundleID: "com.apple.Preview", name: "Preview", everywhere: false, isEnabled: { _ in true }) == nil)
        #expect(TakeoverApp.resolve(bundleID: "com.google.Chrome", name: "Chrome", everywhere: false, isEnabled: off) == nil)
        #expect(TakeoverApp.resolve(bundleID: "com.anthropic.claudefordesktop", name: "Claude", everywhere: false, isEnabled: { $0 == .claude }) == .claude)
        #expect(PanelPreset.thisApp.scope == .thisApp)
    }

    @Test func presetScopes() {
        #expect(PanelPreset.none.scope == .all)
        #expect(PanelPreset.claudeSwitch.scope == .thisApp && PanelPreset.claudeSwitch.isClaude)
        #expect(PanelPreset.tabs.scope == .tabs && !PanelPreset.tabs.isClaude)
        #expect(PanelPreset.claudeNewSession(folder: nil).scope == .all)
    }
}
