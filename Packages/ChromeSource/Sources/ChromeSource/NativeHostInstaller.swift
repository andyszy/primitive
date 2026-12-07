import Foundation

/// Writes the manifest that tells Chrome where the native messaging host lives.
///
/// Chrome reads `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/<name>.json`.
/// macOS privacy keeps most processes out of Chrome's folder, so the app calls `install` only
/// after the user has granted access; everything else here is pure and testable.
public enum NativeHostInstaller {
    public static let hostName = "com.useprimitive.chrome"
    /// The registration the app wrote before it was renamed from Lightspeed. Removed when found.
    public static let legacyHostNames = ["dev.lightspeed.chrome"]
    /// The unpacked (developer) extension. Fixed by the `key` in Chrome/extension/manifest.json.
    public static let extensionID = "oacjclaoelpmehgfcnoiagjalkjkciib"
    /// The Chrome Web Store listing's ID. Replace the placeholder once the listing exists.
    public static let storeExtensionID = "phailjnlfbomocbdadcihdkegapcnheg"
    static let storeIDPlaceholder = "STORE_ID_TBD"
    /// Every extension allowed to talk to the host: the place to add or remove an ID.
    public static var allowedExtensionIDs: [String] {
        [extensionID] + (storeExtensionID == storeIDPlaceholder ? [] : [storeExtensionID])
    }
    public static let hostExecutableName = "primitive-chrome-host"

    public struct Manifest: Codable, Equatable, Sendable {
        public var name: String
        public var description: String
        public var path: String
        public var type: String
        public var allowed_origins: [String]
    }

    public static func manifest(hostPath: String, extensionIDs: [String] = allowedExtensionIDs) -> Manifest {
        Manifest(
            name: hostName,
            description: "Primitive launcher bridge",
            path: hostPath,
            type: "stdio",
            allowed_origins: extensionIDs.map { "chrome-extension://\($0)/" }
        )
    }

    /// The manifest as Chrome will read it: pretty-printed, keys sorted, slashes unescaped.
    public static func manifestData(hostPath: String, extensionIDs: [String] = allowedExtensionIDs) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = (try? encoder.encode(manifest(hostPath: hostPath, extensionIDs: extensionIDs))) ?? Data()
        data.append(0x0A)
        return data
    }

    /// The host binary inside an app bundle: `<App>.app/Contents/MacOS/primitive-chrome-host`.
    public static func hostPath(inAppBundle bundle: URL = Bundle.main.bundleURL) -> String {
        bundle.appendingPathComponent("Contents/MacOS/\(hostExecutableName)").path
    }

    /// Google Chrome's per-user manifest folder. (Chrome Beta, Canary and Chromium use
    /// "Google/Chrome Beta", "Google/Chrome Canary" and "Chromium" instead.)
    public static func manifestDirectory(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts", isDirectory: true)
    }

    public static func manifestURL(in directory: URL) -> URL {
        directory.appendingPathComponent("\(hostName).json")
    }

    /// Writes the manifest atomically, creating the folder if needed. Returns the file written.
    @discardableResult
    public static func install(
        hostPath: String, directory: URL = manifestDirectory(), extensionIDs: [String] = allowedExtensionIDs
    ) throws -> URL {
        precondition(hostPath.hasPrefix("/"), "Chrome needs an absolute host path on macOS")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = manifestURL(in: directory)
        try manifestData(hostPath: hostPath, extensionIDs: extensionIDs).write(to: url, options: .atomic)
        return url
    }

    /// True when the manifest on disk is exactly what `install` would write.
    public static func isInstalled(
        hostPath: String, directory: URL = manifestDirectory(), extensionIDs: [String] = allowedExtensionIDs
    ) -> Bool {
        guard let data = try? Data(contentsOf: manifestURL(in: directory)) else { return false }
        return data == manifestData(hostPath: hostPath, extensionIDs: extensionIDs)
    }

    /// Deletes registrations left by older names of the app. Returns the files removed.
    @discardableResult
    public static func removeLegacyRegistrations(directory: URL = manifestDirectory()) -> [URL] {
        legacyHostNames.compactMap { name in
            let url = directory.appendingPathComponent("\(name).json")
            guard FileManager.default.fileExists(atPath: url.path),
                (try? FileManager.default.removeItem(at: url)) != nil
            else { return nil }
            return url
        }
    }

    public static func uninstall(directory: URL = manifestDirectory()) throws {
        let url = manifestURL(in: directory)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
