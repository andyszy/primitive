import Foundation
import Testing

@testable import ChromeSource

@Suite struct InstallerTests {
    static let expected = """
        {
          "allowed_origins" : [
            "chrome-extension://oacjclaoelpmehgfcnoiagjalkjkciib/",
            "chrome-extension://phailjnlfbomocbdadcihdkegapcnheg/"
          ],
          "description" : "Primitive launcher bridge",
          "name" : "com.useprimitive.chrome",
          "path" : "/Applications/Primitive.app/Contents/MacOS/primitive-chrome-host",
          "type" : "stdio"
        }

        """

    @Test func manifestContentIsExact() {
        let host = NativeHostInstaller.hostPath(inAppBundle: URL(fileURLWithPath: "/Applications/Primitive.app"))
        #expect(host == "/Applications/Primitive.app/Contents/MacOS/primitive-chrome-host")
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
        let host = "/tmp/Primitive.app/Contents/MacOS/primitive-chrome-host"
        #expect(!NativeHostInstaller.isInstalled(hostPath: host, directory: dir))
        let url = try NativeHostInstaller.install(hostPath: host, directory: dir)
        #expect(url.lastPathComponent == "com.useprimitive.chrome.json")
        let decoded = try JSONDecoder().decode(NativeHostInstaller.Manifest.self, from: Data(contentsOf: url))
        #expect(decoded == NativeHostInstaller.manifest(hostPath: host))
        #expect(NativeHostInstaller.isInstalled(hostPath: host, directory: dir))
        #expect(!NativeHostInstaller.isInstalled(hostPath: "/elsewhere/host", directory: dir))
        try NativeHostInstaller.uninstall(directory: dir)
        #expect(!NativeHostInstaller.isInstalled(hostPath: host, directory: dir))
    }

    @Test func removesTheRegistrationFromBeforeTheRename() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nmh-\(UUID().uuidString)/NativeMessagingHosts")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        #expect(NativeHostInstaller.removeLegacyRegistrations(directory: dir).isEmpty)
        try NativeHostInstaller.install(hostPath: "/tmp/Primitive.app/Contents/MacOS/primitive-chrome-host", directory: dir)
        let old = dir.appendingPathComponent("dev.lightspeed.chrome.json")
        try Data("{}".utf8).write(to: old)
        #expect(NativeHostInstaller.removeLegacyRegistrations(directory: dir) == [old])
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: NativeHostInstaller.manifestURL(in: dir).path))
    }
}
