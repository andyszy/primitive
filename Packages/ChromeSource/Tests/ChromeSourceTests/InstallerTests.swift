import Foundation
import Testing

@testable import ChromeSource

@Suite struct InstallerTests {
    static let expected = """
        {
          "allowed_origins" : [
            "chrome-extension://oacjclaoelpmehgfcnoiagjalkjkciib/"
          ],
          "description" : "Lightspeed launcher bridge",
          "name" : "dev.lightspeed.chrome",
          "path" : "/Applications/Lightspeed.app/Contents/MacOS/lightspeed-chrome-host",
          "type" : "stdio"
        }

        """

    @Test func manifestContentIsExact() {
        let host = NativeHostInstaller.hostPath(inAppBundle: URL(fileURLWithPath: "/Applications/Lightspeed.app"))
        #expect(host == "/Applications/Lightspeed.app/Contents/MacOS/lightspeed-chrome-host")
        let text = String(decoding: NativeHostInstaller.manifestData(hostPath: host), as: UTF8.self)
        #expect(text == Self.expected)
    }

    @Test func allowedOriginsSkipThePlaceholderStoreID() {
        let ids = NativeHostInstaller.allowedExtensionIDs
        #expect(ids.first == NativeHostInstaller.extensionID)
        #expect(!ids.contains(NativeHostInstaller.storeIDPlaceholder))
        if NativeHostInstaller.storeExtensionID != NativeHostInstaller.storeIDPlaceholder {
            #expect(ids.contains(NativeHostInstaller.storeExtensionID))
        }
        #expect(NativeHostInstaller.manifest(hostPath: "/x").allowed_origins == ids.map { "chrome-extension://\($0)/" })
    }

    @Test func manifestListsEveryAllowedExtension() {
        let m = NativeHostInstaller.manifest(hostPath: "/x", extensionIDs: ["aaaa", "bbbb"])
        #expect(m.allowed_origins == ["chrome-extension://aaaa/", "chrome-extension://bbbb/"])
    }

    @Test func manifestDirectoryIsChromesUserFolder() {
        #expect(
            NativeHostInstaller.manifestDirectory(home: "/Users/me").path
                == "/Users/me/Library/Application Support/Google/Chrome/NativeMessagingHosts")
    }

    @Test func installsIntoADirectoryAndDetectsIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nmh-\(UUID().uuidString)/NativeMessagingHosts")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let host = "/tmp/Lightspeed.app/Contents/MacOS/lightspeed-chrome-host"
        #expect(!NativeHostInstaller.isInstalled(hostPath: host, directory: dir))
        let url = try NativeHostInstaller.install(hostPath: host, directory: dir)
        #expect(url.lastPathComponent == "dev.lightspeed.chrome.json")
        let decoded = try JSONDecoder().decode(NativeHostInstaller.Manifest.self, from: Data(contentsOf: url))
        #expect(decoded == NativeHostInstaller.manifest(hostPath: host))
        #expect(NativeHostInstaller.isInstalled(hostPath: host, directory: dir))
        #expect(!NativeHostInstaller.isInstalled(hostPath: "/elsewhere/host", directory: dir))
        try NativeHostInstaller.uninstall(directory: dir)
        #expect(!NativeHostInstaller.isInstalled(hostPath: host, directory: dir))
    }
}
