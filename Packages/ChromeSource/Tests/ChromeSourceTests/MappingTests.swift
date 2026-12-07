import Foundation
import LightspeedCore
import Testing

@testable import ChromeSource

@Suite struct MappingTests {
    @Test func mapsAnOpenTab() throws {
        var s = ChromeState()
        s.apply(
            Fx.snapshot(
                "p1", label: "Work",
                tabs: [
                    Fx.tab(
                        42, title: "Add omnibox scoping #412", url: "https://github.com/x/y/pull/412", pinned: true,
                        audible: true, lastAccessed: 1_800_000_000_000, favIconUrl: "https://github.com/favicon.ico")
                ]), connection: 1)
        let item = try #require(ChromeItemMapper.items(from: s).first)
        #expect(item.id == ItemID(source: .chrome, key: "p1:42"))
        #expect(item.kind == .tab)
        #expect(item.title == "Add omnibox scoping #412")
        #expect(item.subtitle == "github.com")
        #expect(item.detail == "https://github.com/x/y/pull/412")
        #expect(item.url == URL(string: "https://github.com/x/y/pull/412"))
        #expect(item.lastUsed == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(item.isOpen)
        #expect(item.icon == .favicon(pageURL: URL(string: "https://github.com/x/y/pull/412")!))
        #expect(item.bundleID == "com.google.Chrome")
        #expect(item.keywords == ["pinned", "audible"])
        #expect(item.badge == nil)  // only one profile
    }

    @Test func badgesTabsWithTheProfileLabelOnlyWhenSeveralAreConnected() {
        var s = ChromeState()
        s.apply(Fx.snapshot("a", label: "Work", tabs: [Fx.tab(1, url: "https://a.test/")]), connection: 1)
        s.apply(Fx.snapshot("b", label: "Home", tabs: [Fx.tab(1, url: "https://b.test/")]), connection: 2)
        let tabs = ChromeItemMapper.items(from: s).filter { $0.kind == .tab }
        #expect(Set(tabs.compactMap(\.badge)) == ["Work", "Home"])
        #expect(Set(tabs.map(\.id.key)) == ["a:1", "b:1"])
        s.disconnect(2)
        #expect(ChromeItemMapper.items(from: s).filter { $0.kind == .tab }.map(\.badge) == [nil])
    }

    @Test func untitledTabsUseTheirURL() {
        var s = ChromeState()
        s.apply(Fx.snapshot("p", tabs: [Fx.tab(1, url: "https://blank.test/")]), connection: 1)
        #expect(ChromeItemMapper.items(from: s).first?.title == "https://blank.test/")
    }

    @Test func mapsHistoryAndBookmarks() throws {
        var s = ChromeState()
        s.apply(Fx.history("p", [("Hacker News", "https://news.ycombinator.com/", 1_800_000_000_000)]), connection: 1)
        s.apply(Fx.bookmarks("p", [("Linear", "https://linear.app/"), ("Dup", "https://linear.app/")]), connection: 1)
        let items = ChromeItemMapper.items(from: s)
        let h = try #require(items.first { $0.kind == .history })
        #expect(h.id.key == "h:https://news.ycombinator.com/")
        #expect(h.subtitle == "news.ycombinator.com")
        #expect(!h.isOpen)
        #expect(h.lastUsed == Date(timeIntervalSince1970: 1_800_000_000))
        let b = items.filter { $0.kind == .bookmark }
        #expect(b.map(\.title) == ["Linear"])  // one row per URL
        #expect(b.first?.id.key == "b:https://linear.app/")
    }

    @Test func usesAppleScriptTabsOnlyWithoutAnExtension() {
        let asTabs = [
            AppleScriptTab(windowId: 77, index: 1, title: "One", url: "https://one.test/", isActive: true, windowOrder: 0),
            AppleScriptTab(windowId: 77, index: 2, title: "Two", url: "https://two.test/", isActive: false, windowOrder: 0),
        ]
        var s = ChromeState()
        let fallback = ChromeItemMapper.items(from: s, appleScriptTabs: asTabs)
        #expect(fallback.map(\.id.key) == ["as:77:1", "as:77:2"])
        #expect(fallback.allSatisfy { $0.kind == .tab && $0.isOpen })
        s.apply(Fx.snapshot("p", tabs: [Fx.tab(1, url: "https://ext.test/")]), connection: 1)
        #expect(ChromeItemMapper.items(from: s, appleScriptTabs: asTabs).map(\.id.key) == ["p:1"])
    }

    @Test func parsesItemKeysBack() {
        #expect(ChromeItemMapper.ref(forKey: "abc-123:42") == .extensionTab(profile: "abc-123", tabId: 42))
        #expect(ChromeItemMapper.ref(forKey: "as:9:3") == .appleScript(windowId: 9, index: 3))
        #expect(ChromeItemMapper.ref(forKey: "h:https://a.test/x?y=1") == .history(url: "https://a.test/x?y=1"))
        #expect(ChromeItemMapper.ref(forKey: "b:https://b.test/") == .bookmark(url: "https://b.test/"))
        #expect(ChromeItemMapper.ref(forKey: "nonsense") == nil)
    }

    @Test func supportedActionsDependOnTheKindOfRow() {
        let source = ChromeSource(configuration: .init(socketPath: "/nonexistent/x.sock", appleScriptFallback: false))
        let tab = Item(id: ItemID(source: .chrome, key: "p:1"), kind: .tab, title: "t")
        let asTab = Item(id: ItemID(source: .chrome, key: "as:1:1"), kind: .tab, title: "t")
        let history = Item(id: ItemID(source: .chrome, key: "h:https://a.test/"), kind: .history, title: "h")
        #expect(source.supportedActions(for: tab) == [.activate, .openStandalone, .revealInNativeNav, .close])
        #expect(source.supportedActions(for: asTab) == [.activate, .close])
        #expect(source.supportedActions(for: history) == [.activate])
    }

    @Test func decodesWireMessages() throws {
        let tabs = try ChromeInbound.decode(
            Data(
                #"""
                {"type":"tabs","v":1,"profileInstanceId":"p","profileLabel":"Work","sentAt":1,"focusedWindowId":null,
                 "lastFocusedWindowId":5,"lastFocusedAt":10,
                 "windows":[{"windowId":5,"focused":false,"type":"normal","state":"maximized","incognito":false}],
                 "tabs":[{"tabId":1,"windowId":5,"index":0,"title":"T","url":"https://t.test/","favIconUrl":null,
                          "active":true,"pinned":false,"audible":false,"incognito":false,"lastAccessed":null}]}
                """#.utf8))
        guard case .tabs(let snap) = tabs else {
            Issue.record("not tabs")
            return
        }
        #expect(snap.lastFocusedWindowId == 5 && snap.tabs.count == 1 && snap.windows[0].state == "maximized")
        let reply = try ChromeInbound.decode(
            Data(#"{"type":"reply","id":"9","ok":true,"tab":{"tabId":1,"windowId":2,"title":"T","url":"u"}}"#.utf8))
        #expect(reply == .reply(ChromeReply(id: "9", ok: true, tab: .init(tabId: 1, windowId: 2, title: "T", url: "u"))))
        #expect(try ChromeInbound.decode(Data(#"{"type":"future","x":1}"#.utf8)) == .unknown("future"))
    }

    @Test func encodesCommandsWithTypeFirst() throws {
        let data = ChromeCommand.moveTabToNewWindow(tabId: 3, popup: true).encoded(id: "c1")
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix(#"{"type":"command","#))
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["name"] as? String == "moveTabToNewWindow")
        #expect(obj["id"] as? String == "c1")
        #expect(obj["tabId"] as? Int == 3)
        #expect(obj["popup"] as? Bool == true)
        #expect(obj["url"] == nil)
        let nav = String(decoding: ChromeCommand.navigateActiveTab(url: "https://a.test/?q=\"x\"").encoded(id: "2"), as: UTF8.self)
        #expect(nav.hasPrefix(#"{"type":"command","#))
        #expect(nav.contains(#""url":"https://a.test/?q=\"x\"""#))
    }

    @Test func encodesGroupingAndReloadCommands() throws {
        func obj(_ c: ChromeCommand) throws -> [String: Any] {
            let data = c.encoded(id: "k")
            #expect(String(decoding: data, as: UTF8.self).hasPrefix(#"{"type":"command","#))
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let g = try obj(.groupTabWith(tabId: 7, anchorTabId: 9))
        #expect(g["name"] as? String == "groupTabWith" && g["tabId"] as? Int == 7 && g["anchorTabId"] as? Int == 9)
        #expect(g["windowId"] == nil && g["url"] == nil)
        let u = try obj(.ungroupTab(tabId: 7))
        #expect(u["name"] as? String == "ungroupTab" && u["tabId"] as? Int == 7 && u["anchorTabId"] == nil)
        let r = try obj(.reloadSelf)
        #expect(r["name"] as? String == "reloadSelf" && r.count == 3)
    }

    @Test func decodesNewReplyFieldsAndGroupIds() throws {
        let open = try ChromeInbound.decode(Data(#"{"type":"reply","id":"1","ok":true,"tabId":55,"windowId":3}"#.utf8))
        #expect(open == .reply(ChromeReply(id: "1", ok: true, windowId: 3, tabId: 55)))
        let group = try ChromeInbound.decode(Data(#"{"type":"reply","id":"2","ok":true,"groupId":8,"windowId":3}"#.utf8))
        #expect(group == .reply(ChromeReply(id: "2", ok: true, windowId: 3, groupId: 8)))
        guard case .reply(let nf) = try ChromeInbound.decode(Data(#"{"type":"reply","id":"3","ok":false,"error":"notFound"}"#.utf8)) else {
            Issue.record("not a reply")
            return
        }
        #expect(nf.isNotFound)
        #expect(!ChromeReply(id: "4", ok: false, error: "unknown command groupTabWith").isNotFound)
        let reload = try ChromeInbound.decode(Data(#"{"type":"reply","id":"5","ok":true,"version":"0.2.0"}"#.utf8))
        #expect(reload == .reply(ChromeReply(id: "5", ok: true, version: "0.2.0")))
        // Old helpers send no groupId; new ones send -1 or a group.
        let tabs = try ChromeInbound.decode(Data(#"""
            {"type":"tabs","profileInstanceId":"p","windows":[],"tabs":[
            {"tabId":1,"windowId":2,"index":0,"title":"","url":"","active":false,"pinned":false,"audible":false,"incognito":false},
            {"tabId":3,"windowId":2,"index":1,"title":"","url":"","active":false,"pinned":false,"audible":false,"incognito":false,"groupId":-1},
            {"tabId":4,"windowId":2,"index":2,"title":"","url":"","active":false,"pinned":false,"audible":false,"incognito":false,"groupId":12}]}
            """#.utf8))
        guard case .tabs(let snap) = tabs else {
            Issue.record("not tabs")
            return
        }
        #expect(snap.tabs.map(\.groupId) == [nil, -1, 12])
    }
}
