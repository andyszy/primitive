import AppKit
import Foundation

/// One tab as AppleScript reports it.
public struct AppleScriptTab: Sendable, Equatable {
    public var windowId: Int
    /// 1-based, as AppleScript counts.
    public var index: Int
    public var title: String
    public var url: String
    public var isActive: Bool
    /// Position of the window, front first.
    public var windowOrder: Int

    public init(windowId: Int, index: Int, title: String, url: String, isActive: Bool, windowOrder: Int) {
        self.windowId = windowId
        self.index = index
        self.title = title
        self.url = url
        self.isActive = isActive
        self.windowOrder = windowOrder
    }
}

/// The fallback when no extension is connected: one AppleScript run that reads every window's
/// id, active tab index, tab titles and tab URLs (four Apple events in total), and tab
/// activation by AppleScript. All scripts run on one serial queue, never the main thread.
/// Nothing here launches Chrome: every call first checks that Chrome is running.
public enum AppleScriptTabs {
    private static let queue = DispatchQueue(label: "lightspeed.chrome.applescript")

    static let listScript = """
        tell application id "com.google.Chrome"
            set ids to id of every window
            set actives to active tab index of every window
            set titles to title of every tab of every window
            set urls to URL of every tab of every window
            return {ids, actives, titles, urls}
        end tell
        """

    public static var isChromeRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: ChromeItemMapper.bundleID).isEmpty
    }

    /// Every tab of every window, or an error (Automation permission refused, Chrome not running).
    public static func list() async throws -> [AppleScriptTab] {
        guard isChromeRunning else { return [] }
        return try await run(listScript, parse)
    }

    /// Selects the tab, raises its window and brings Chrome to the front.
    public static func activate(windowId: Int, index: Int) async throws {
        guard isChromeRunning else { throw ChromeSourceError.chromeNotRunning }
        try await run(
            """
            tell application id "com.google.Chrome"
                set w to first window whose id is \(windowId)
                set active tab index of w to \(index)
                set index of w to 1
                activate
            end tell
            """)
    }

    /// Closes one tab without bringing Chrome forward.
    public static func close(windowId: Int, index: Int) async throws {
        guard isChromeRunning else { throw ChromeSourceError.chromeNotRunning }
        try await run(
            """
            tell application id "com.google.Chrome"
                close tab \(index) of (first window whose id is \(windowId))
            end tell
            """)
    }

    /// The front window's active tab.
    public static func frontTab() async throws -> (title: String, url: String)? {
        guard isChromeRunning else { return nil }
        return try await run(
            """
            tell application id "com.google.Chrome"
                if (count of windows) is 0 then return {}
                set t to active tab of front window
                return {title of t, URL of t}
            end tell
            """
        ) { d in
            guard d.numberOfItems == 2 else { return nil }
            return (d.atIndex(1)?.stringValue ?? "", d.atIndex(2)?.stringValue ?? "")
        }
    }

    public static func navigateFrontTab(to url: URL) async throws {
        guard isChromeRunning else { throw ChromeSourceError.chromeNotRunning }
        try await run(
            """
            tell application id "com.google.Chrome"
                set URL of active tab of front window to \(quoted(url.absoluteString))
                activate
            end tell
            """)
    }

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func run(_ source: String) async throws {
        try await run(source) { _ in () }
    }

    /// Runs a script on the AppleScript queue and converts its result there.
    static func run<T: Sendable>(
        _ source: String, _ transform: @escaping @Sendable (NSAppleEventDescriptor) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            queue.async {
                var error: NSDictionary?
                let script = NSAppleScript(source: source)
                if let result = script?.executeAndReturnError(&error) {
                    c.resume(with: Result { try transform(result) })
                } else {
                    let number = (error?[NSAppleScript.errorNumber] as? Int) ?? 0
                    c.resume(throwing: ChromeSourceError.appleScript(number))
                }
            }
        }
    }

    /// Parses `{ids, actives, titles, urls}` where titles and urls are lists of lists.
    static func parse(_ d: NSAppleEventDescriptor) throws -> [AppleScriptTab] {
        guard d.numberOfItems == 4,
            let ids = d.atIndex(1), let actives = d.atIndex(2), let titles = d.atIndex(3), let urls = d.atIndex(4)
        else { return [] }
        var out: [AppleScriptTab] = []
        let windows = ids.numberOfItems
        guard windows > 0 else { return [] }
        for w in 1...windows {
            let windowId = Int(ids.atIndex(w)?.int32Value ?? 0)
            let active = Int(actives.atIndex(w)?.int32Value ?? 0)
            guard let ts = titles.atIndex(w), let us = urls.atIndex(w), us.numberOfItems > 0 else { continue }
            for i in 1...us.numberOfItems {
                out.append(
                    AppleScriptTab(
                        windowId: windowId, index: i, title: ts.atIndex(i)?.stringValue ?? "",
                        url: us.atIndex(i)?.stringValue ?? "", isActive: i == active, windowOrder: w - 1))
            }
        }
        return out
    }
}
