import ChromeWire
import Foundation
import LightspeedCore
import Testing

@testable import ChromeSource

/// Other Chromium browsers (Arc, Brave, …) running the same helper.
@Suite struct BrowserTests {
    static let arc = "company.thebrowser.Browser"

    @Test func hostInfoDecodes() throws {
        let m = try ChromeInbound.decode(Data(#"{"type":"hostInfo","browserBundleID":"company.thebrowser.Browser"}"#.utf8))
        #expect(m == .hostInfo(browserBundleID: Self.arc))
        #expect(m.profileInstanceId == nil)
    }

    @Test func aConnectionsBrowserTagsItsProfileEitherOrder() {
        var s = ChromeState()
        // hostInfo first (what the host does), then the profile's messages.
        let changedBeforeAnyProfile = s.apply(.hostInfo(browserBundleID: Self.arc), connection: 1)
        #expect(!changedBeforeAnyProfile)
        s.apply(Fx.snapshot("a", tabs: [Fx.tab(1, url: "https://a.test/")]), connection: 1)
        #expect(s.profiles["a"]?.browser == Self.arc)
        // A profile first, hostInfo later (a replay after reconnect).
        s.apply(Fx.snapshot("b", tabs: [Fx.tab(1, url: "https://b.test/")]), connection: 2)
        #expect(s.profiles["b"]?.browser == "com.google.Chrome")
        let changed = s.apply(.hostInfo(browserBundleID: "com.brave.Browser"), connection: 2)
        #expect(changed)
        #expect(s.profiles["b"]?.browser == "com.brave.Browser")
        // A new connection without hostInfo doesn't inherit the old one's browser.
        s.disconnect(1)
        s.apply(Fx.snapshot("c", tabs: [Fx.tab(1, url: "https://c.test/")]), connection: 1)
        #expect(s.profiles["c"]?.browserBundleID == nil)
    }

    @Test func tabsCarryTheirBrowserAndSayWhichOne() throws {
        var s = ChromeState()
        s.apply(.hostInfo(browserBundleID: Self.arc), connection: 1)
        s.apply(Fx.snapshot("a", label: "Chrome", tabs: [Fx.tab(1, url: "https://a.test/")]), connection: 1)
        s.apply(.hello(ChromeHello(profileInstanceId: "a", profileEmail: "Me@x.test")), connection: 1)
        s.apply(Fx.history("a", [("A", "https://h.test/", 1)]), connection: 1)
        var items = ChromeItemMapper.items(
            from: s, profileColors: [Self.arc: ["me@x.test": 0x112233], "com.google.Chrome": ["me@x.test": 0x445566]])
        let tab = try #require(items.first { $0.kind == .tab })
        #expect(tab.bundleID == Self.arc)
        #expect(tab.badge == "Arc")  // the only profile, but not Chrome: say so
        #expect(tab.badgeColor == 0x112233)
        #expect(tab.keywords.contains("arc"))
        #expect(items.first { $0.kind == .history }?.bundleID == Self.arc)

        // A second Arc profile and a Chrome profile.
        s.apply(.hostInfo(browserBundleID: Self.arc), connection: 2)
        s.apply(Fx.snapshot("b", label: "Home", tabs: [Fx.tab(1, url: "https://b.test/")]), connection: 2)
        s.apply(Fx.snapshot("c", label: "Work", tabs: [Fx.tab(1, url: "https://c.test/")]), connection: 3)
        items = ChromeItemMapper.items(from: s)
        let badges = Dictionary(uniqueKeysWithValues: items.filter { $0.kind == .tab }.map { ($0.id.key, $0.badge) })
        #expect(badges == ["a:1": "Arc · Chrome", "b:1": "Arc · Home", "c:1": "Work"])
    }

    @Test func launchingAppPaths() {
        #expect(LaunchingApp.outermostAppPath("/Applications/Arc.app/Contents/MacOS/Arc") == "/Applications/Arc.app")
        #expect(
            LaunchingApp.outermostAppPath(
                "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Y.app/Contents/MacOS/Y")
                == "/Applications/Google Chrome.app")
        #expect(LaunchingApp.outermostAppPath("/usr/bin/swift") == nil)
        #expect(LaunchingApp.bundleID(ofAppAt: "/System/Applications/Calculator.app") == "com.apple.calculator")
    }

    @Test func everyBrowserHasItsOwnManifestFolderAndTheSameOrigins() {
        let dirs = ChromiumBrowsers.all.map { $0.manifestDirectory(home: "/Users/me").path }
        #expect(Set(dirs).count == ChromiumBrowsers.all.count)
        #expect(dirs.contains("/Users/me/Library/Application Support/Arc/User Data/NativeMessagingHosts"))
        #expect(dirs.contains("/Users/me/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"))
        #expect(ChromiumBrowsers.chrome.manifestDirectory(home: "/Users/me") == NativeHostInstaller.manifestDirectory(home: "/Users/me"))
        #expect(
            NativeHostInstaller.manifest(hostPath: "/x").allowed_origins
                == NativeHostInstaller.allowedExtensionIDs.map { "chrome-extension://\($0)/" })
    }
}
