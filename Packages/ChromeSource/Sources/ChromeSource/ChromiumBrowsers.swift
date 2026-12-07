import AppKit
import Foundation

/// A Chromium browser the Lightspeed Helper extension runs in unchanged. Each one reads native
/// messaging manifests from its own folder and keeps its profiles in its own `Local State`.
public struct ChromiumBrowser: Sendable, Equatable {
    public var bundleID: String
    /// Shown as the row badge for tabs outside Google Chrome.
    public var name: String
    /// The browser's user data folder, relative to `~/Library/Application Support`.
    public var userDataPath: String

    public init(bundleID: String, name: String, userDataPath: String) {
        self.bundleID = bundleID
        self.name = name
        self.userDataPath = userDataPath
    }

    public func userDataDirectory(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/" + userDataPath, isDirectory: true)
    }

    /// Where this browser looks for `dev.lightspeed.chrome.json`.
    public func manifestDirectory(home: String = NSHomeDirectory()) -> URL {
        userDataDirectory(home: home).appendingPathComponent("NativeMessagingHosts", isDirectory: true)
    }

    /// The browser's profile list (`profile.info_cache`), for profile colors.
    public func localStateURL(home: String = NSHomeDirectory()) -> URL {
        userDataDirectory(home: home).appendingPathComponent("Local State")
    }
}

public enum ChromiumBrowsers {
    public static let chrome = ChromiumBrowser(bundleID: "com.google.Chrome", name: "Chrome", userDataPath: "Google/Chrome")

    /// Google Chrome first.
    public static let all: [ChromiumBrowser] = [
        chrome,
        ChromiumBrowser(bundleID: "company.thebrowser.Browser", name: "Arc", userDataPath: "Arc/User Data"),
        ChromiumBrowser(bundleID: "company.thebrowser.dia", name: "Dia", userDataPath: "Dia/User Data"),
        ChromiumBrowser(bundleID: "com.brave.Browser", name: "Brave", userDataPath: "BraveSoftware/Brave-Browser"),
        ChromiumBrowser(bundleID: "com.microsoft.edgemac", name: "Edge", userDataPath: "Microsoft Edge"),
        ChromiumBrowser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", userDataPath: "Vivaldi"),
    ]

    public static func browser(bundleID: String?) -> ChromiumBrowser? {
        guard let bundleID else { return nil }
        return all.first { $0.bundleID == bundleID }
    }

    /// Browsers that are installed and have been run (their user data folder exists). Nothing
    /// is written for the others, including ones whose data outlived the app.
    public static func installed(home: String = NSHomeDirectory()) -> [ChromiumBrowser] {
        all.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil
                && FileManager.default.fileExists(atPath: $0.userDataDirectory(home: home).path)
        }
    }
}
