import Foundation

/// One installed application found on disk.
public struct InstalledApp: Sendable, Hashable {
    public var bundleID: String?
    public var name: String
    public var url: URL
    /// Item key: bundle id, falling back to the path.
    public var key: String { bundleID ?? url.path }
    public init(bundleID: String?, name: String, url: URL) {
        self.bundleID = bundleID
        self.name = name
        self.url = url
    }
}

/// Scans app folders. Pure with respect to its inputs (reads only the given roots).
public enum AppCatalog {
    public static func defaultRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
        ]
    }

    /// Finds `.app` bundles directly inside each root and inside one level of plain
    /// subfolders. Dedupes by bundle id (earlier root wins; fallback key is the path).
    /// Background-only apps (LSBackgroundOnly) are skipped. Result is sorted by name.
    public static func scan(roots: [URL], fileManager: FileManager = .default) -> [InstalledApp] {
        var seen = Set<String>()
        var result: [InstalledApp] = []
        for root in roots {
            for appURL in appBundles(in: root, fileManager: fileManager) {
                guard let app = read(appURL) else { continue }
                if seen.insert(app.key).inserted { result.append(app) }
            }
        }
        return result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func appBundles(in root: URL, fileManager: FileManager) -> [URL] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])
        else { return [] }
        var out: [URL] = []
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            if entry.pathExtension == "app" {
                out.append(entry)
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let inner = (try? fileManager.contentsOfDirectory(
                    at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                out.append(contentsOf: inner.filter { $0.pathExtension == "app" }.sorted { $0.path < $1.path })
            }
        }
        return out
    }

    static func read(_ appURL: URL) -> InstalledApp? {
        let fileName = appURL.deletingPathExtension().lastPathComponent
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        var info: [String: Any] = [:]
        if let data = try? Data(contentsOf: plistURL),
            let any = try? PropertyListSerialization.propertyList(from: data, format: nil),
            let dict = any as? [String: Any]
        {
            info = dict
        }
        if truthy(info["LSBackgroundOnly"]) { return nil }
        let localized = Bundle(url: appURL)?.localizedInfoDictionary
        let name = displayName(info: info, localizedInfo: localized, fileName: fileName)
        let id = (info["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return InstalledApp(bundleID: id, name: name, url: appURL)
    }

    /// CFBundleDisplayName, then CFBundleName (localized values win), then the file name.
    public static func displayName(
        info: [String: Any], localizedInfo: [String: Any]? = nil, fileName: String
    ) -> String {
        func pick(_ key: String) -> String? {
            for dict in [localizedInfo, info] {
                if let s = dict?[key] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                    return s
                }
            }
            return nil
        }
        return pick("CFBundleDisplayName") ?? pick("CFBundleName") ?? fileName
    }

    /// Last dotted component of a bundle id ("com.apple.Safari" -> "Safari").
    public static func bundleIDKeyword(_ bundleID: String?) -> String? {
        guard let last = bundleID?.split(separator: ".").last, !last.isEmpty else { return nil }
        return String(last)
    }

    private static func truthy(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return ["1", "true", "yes"].contains(s.lowercased()) }
        return false
    }
}
