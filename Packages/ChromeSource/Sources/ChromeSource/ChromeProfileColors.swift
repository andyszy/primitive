import Foundation
import OSLog

/// Each Chrome profile's color, keyed by its Google account, read from Chrome's `Local State`
/// (`profile.info_cache.<dir>`). Extensions can't read the theme, so this is the only source.
/// Re-read only when the file changes. Reads nothing but the account and color fields.
final class ChromeProfileColors: @unchecked Sendable {
    private let url: URL
    private var mtime: Date?
    private var cached: [String: UInt32] = [:]
    private let log = Logger(subsystem: "com.useprimitive.app", category: "chrome")

    init(url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Google/Chrome/Local State"))
    {
        self.url = url
    }

    /// Called from the source's actor only.
    func current() -> [String: UInt32] {
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard m != mtime else { return cached }
        mtime = m
        do {
            cached = Self.parse(try Data(contentsOf: url))
            log.notice("chrome profile colors: \(self.cached.count, privacy: .public) profiles")
        } catch {
            log.error("chrome profile colors: can't read Local State (\(String(describing: (error as NSError).code), privacy: .public))")
            cached = [:]
        }
        return cached
    }

    /// Color keys in the order Chrome versions have used them; values are signed ARGB ints.
    static let colorKeys = ["profile_highlight_color", "profile_color_seed", "default_avatar_fill_color"]

    static func parse(_ data: Data) -> [String: UInt32] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let cache = (root["profile"] as? [String: Any])?["info_cache"] as? [String: Any]
        else { return [:] }
        var out: [String: UInt32] = [:]
        for case let entry as [String: Any] in cache.values {
            guard let email = (entry["user_name"] as? String)?.lowercased(), !email.isEmpty else { continue }
            for key in colorKeys {
                if let n = (entry[key] as? NSNumber)?.int64Value {
                    out[email] = UInt32(truncatingIfNeeded: n) & 0xFFFFFF
                    break
                }
            }
        }
        return out
    }
}
