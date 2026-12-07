import CoreGraphics
import Foundation
import Testing

@testable import SystemSources

private func makeApp(
    _ dir: URL, _ fileName: String, info: [String: Any]?
) throws {
    let app = dir.appendingPathComponent(fileName + ".app")
    let contents = app.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    if let info {
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }
}

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("lightspeed-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct AppCatalogTests {
    @Test func dedupesByBundleIDAndRespectsRootOrder() throws {
        let base = try tempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let a = base.appendingPathComponent("A")
        let b = base.appendingPathComponent("B")
        try makeApp(a, "Foo", info: ["CFBundleIdentifier": "com.x.foo", "CFBundleName": "Foo A"])
        try makeApp(b, "Foo Copy", info: ["CFBundleIdentifier": "com.x.foo", "CFBundleName": "Foo B"])
        try makeApp(b, "Other", info: ["CFBundleIdentifier": "com.x.other"])

        let apps = AppCatalog.scan(roots: [a, b])
        #expect(apps.count == 2)
        #expect(apps.first { $0.bundleID == "com.x.foo" }?.name == "Foo A")
        #expect(apps.first { $0.bundleID == "com.x.other" }?.name == "Other")

        let reversed = AppCatalog.scan(roots: [b, a])
        #expect(reversed.first { $0.bundleID == "com.x.foo" }?.name == "Foo B")
    }

    @Test func scansOneSubfolderLevelOnly() throws {
        let base = try tempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        try makeApp(base.appendingPathComponent("Utilities"), "Util", info: ["CFBundleIdentifier": "com.x.util"])
        try makeApp(
            base.appendingPathComponent("Utilities/Deeper"), "TooDeep",
            info: ["CFBundleIdentifier": "com.x.deep"])
        let ids = Set(AppCatalog.scan(roots: [base]).compactMap(\.bundleID))
        #expect(ids == ["com.x.util"])
    }

    @Test func fallsBackToPathKeyAndFileName() throws {
        let base = try tempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        try makeApp(base, "No Plist", info: nil)
        let apps = AppCatalog.scan(roots: [base])
        #expect(apps.count == 1)
        #expect(apps[0].bundleID == nil)
        #expect(apps[0].name == "No Plist")
        #expect(apps[0].key == apps[0].url.path)
    }

    @Test func skipsBackgroundOnlyApps() throws {
        let base = try tempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        try makeApp(base, "Helper", info: ["CFBundleIdentifier": "com.x.h", "LSBackgroundOnly": true])
        try makeApp(base, "Menu", info: ["CFBundleIdentifier": "com.x.m", "LSUIElement": true])
        #expect(AppCatalog.scan(roots: [base]).map(\.bundleID) == ["com.x.m"])
    }

    @Test func missingRootIsIgnored() {
        #expect(AppCatalog.scan(roots: [URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")]).isEmpty)
    }

    @Test func displayNamePrecedence() {
        let info: [String: Any] = ["CFBundleDisplayName": "Display", "CFBundleName": "Name"]
        #expect(AppCatalog.displayName(info: info, fileName: "File") == "Display")
        #expect(AppCatalog.displayName(info: ["CFBundleName": "Name"], fileName: "File") == "Name")
        #expect(AppCatalog.displayName(info: ["CFBundleName": "  "], fileName: "File") == "File")
        #expect(
            AppCatalog.displayName(info: info, localizedInfo: ["CFBundleDisplayName": "Localisé"], fileName: "F")
                == "Localisé")
    }

    @Test func bundleIDKeyword() {
        #expect(AppCatalog.bundleIDKeyword("com.apple.Safari") == "Safari")
        #expect(AppCatalog.bundleIDKeyword("single") == "single")
        #expect(AppCatalog.bundleIDKeyword(nil) == nil)
        #expect(AppCatalog.bundleIDKeyword("") == nil)
    }
}

@Suite struct MRUTests {
    @Test func ordersNewestFirst() {
        var m = MRU<String>()
        let t = Date(timeIntervalSince1970: 1000)
        m.touch("a", at: t)
        m.touch("b", at: t.addingTimeInterval(5))
        m.touch("c", at: t.addingTimeInterval(2))
        #expect(m.ordered() == ["b", "c", "a"])
        m.touch("a", at: t.addingTimeInterval(10))
        #expect(m.ordered() == ["a", "b", "c"])
    }

    @Test func seedDoesNotOverwrite() {
        var m = MRU<String>()
        let t = Date(timeIntervalSince1970: 1000)
        m.touch("a", at: t.addingTimeInterval(50))
        m.seedIfAbsent("a", at: t)
        m.seedIfAbsent("b", at: t)
        #expect(m.date(for: "a") == t.addingTimeInterval(50))
        #expect(m.date(for: "b") == t)
    }

    @Test func retainDropsUnknownKeys() {
        var m = MRU<String>()
        m.touch("a"); m.touch("b")
        m.retain(["b"])
        #expect(m.date(for: "a") == nil)
        #expect(m.count == 1)
    }
}

@Suite struct WindowFilterTests {
    private func win(
        id: Int, pid: Int, layer: Int = 0, w: Double = 800, h: Double = 600, alpha: Double = 1,
        onScreen: Bool = true
    ) -> [String: Any] {
        [
            "kCGWindowNumber": id, "kCGWindowOwnerPID": pid, "kCGWindowLayer": layer,
            "kCGWindowAlpha": alpha, "kCGWindowIsOnscreen": onScreen,
            "kCGWindowOwnerName": "App\(pid)",
            "kCGWindowBounds": ["X": 0.0, "Y": 0.0, "Width": w, "Height": h],
        ]
    }

    @Test func keepsOnlyNormalSizedLayerZeroWindows() {
        let info = [
            win(id: 1, pid: 10),
            win(id: 2, pid: 10, layer: 25),  // menu bar item / overlay
            win(id: 3, pid: 10, w: 20, h: 20),  // tiny helper
            win(id: 4, pid: 10, alpha: 0),  // invisible
            win(id: 5, pid: 99),  // our own pid
            win(id: 6, pid: 11, onScreen: false),  // other Space or minimized
            win(id: 7, pid: 12),  // not a regular app
        ]
        let out = WindowFilter.candidates(from: info, excludingPID: 99, allowedPIDs: [10, 11])
        #expect(out.map(\.windowID) == [1, 6])
        #expect(out[0].isOnScreen && !out[1].isOnScreen)
        #expect(out[0].ownerName == "App10")
    }

    @Test func noAllowListKeepsAllOtherPIDs() {
        let out = WindowFilter.candidates(from: [win(id: 1, pid: 10), win(id: 2, pid: 12)], excludingPID: 99)
        #expect(out.count == 2)
    }

    @Test func skipsMalformedEntries() {
        let out = WindowFilter.candidates(
            from: [["kCGWindowNumber": 1], ["kCGWindowOwnerPID": 5], win(id: 2, pid: 5)], excludingPID: 1)
        #expect(out.map(\.windowID) == [2])
    }
}
