import Foundation

/// Writes the manifest that tells Chrome where the native messaging host lives.
///
/// Chrome reads `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/<name>.json`.
/// macOS privacy keeps most processes out of Chrome's folder, so the app calls `install` only
/// after the user has granted access; everything else here is pure and testable.
public enum NativeHostInstaller {
    public static let hostName = "dev.lightspeed.chrome"
    /// Fixed by the `key` in Chrome/extension/manifest.json.
    public static let extensionID = "oacjclaoelpmehgfcnoiagjalkjkciib"
    public static let hostExecutableName = "lightspeed-chrome-host"

    public struct Manifest: Codable, Equatable, Sendable {
        public var name: String
        public var description: String
        public var path: String
        public var type: String
        public var allowed_origins: [String]
    }

    public static func manifest(hostPath: String, extensionIDs: [String] = [extensionID]) -> Manifest {
        Manifest(
            name: hostName,
            description: "Lightspeed launcher bridge",
            path: hostPath,
            type: "stdio",
            allowed_origins: extensionIDs.map { "chrome-extension://\($0)/" }
        )
    }

    /// The manifest as Chrome will read it: pretty-printed, keys sorted, slashes unescaped.
    public static func manifestData(hostPath: String, extensionIDs: [String] = [extensionID]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = (try? encoder.encode(manifest(hostPath: hostPath, extensionIDs: extensionIDs))) ?? Data()
        data.append(0x0A)
        return data
    }

    /// The host binary inside an app bundle: `<App>.app/Contents/MacOS/lightspeed-chrome-host`.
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
        hostPath: String, directory: URL = manifestDirectory(), extensionIDs: [String] = [extensionID]
    ) throws -> URL {
        precondition(hostPath.hasPrefix("/"), "Chrome needs an absolute host path on macOS")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = manifestURL(in: directory)
        try manifestData(hostPath: hostPath, extensionIDs: extensionIDs).write(to: url, options: .atomic)
        return url
    }

    /// True when the manifest on disk is exactly what `install` would write.
    public static func isInstalled(
        hostPath: String, directory: URL = manifestDirectory(), extensionIDs: [String] = [extensionID]
    ) -> Bool {
        guard let data = try? Data(contentsOf: manifestURL(in: directory)) else { return false }
        return data == manifestData(hostPath: hostPath, extensionIDs: extensionIDs)
    }

    public static func uninstall(directory: URL = manifestDirectory()) throws {
        let url = manifestURL(in: directory)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
