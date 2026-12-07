import Foundation

/// What we know about one Chrome profile (one extension install).
public struct ChromeProfileState: Sendable, Equatable {
    public var id: String
    public var label: String
    /// The profile's Google account, from the helper's hello (used to find its color).
    public var email: String?
    /// The Chromium browser this profile lives in, as its native host reported it. Nil for
    /// Google Chrome when the host is older than multi-browser support.
    public var browserBundleID: String?
    /// The host connection this profile speaks through, nil once it has gone.
    public var connection: Int?
    public var extensionVersion: String?
    /// Latest tab snapshot. Dropped when the connection closes.
    public var tabs: ChromeTabsSnapshot?
    /// Kept after the connection closes, so history and bookmarks stay searchable with Chrome quit.
    public var history: [ChromeHistoryEntry] = []
    public var bookmarks: [ChromeBookmark] = []
    /// When a window of this profile last took focus (ms since 1970), else when it connected.
    public var lastFocusedAt: Double = 0

    public var isConnected: Bool { connection != nil }
    /// The browser's bundle id, Google Chrome when unknown.
    public var browser: String { browserBundleID ?? ChromiumBrowsers.chrome.bundleID }
}

/// Pure reduction of wire messages into per-profile state. No I/O, no clock unless passed.
public struct ChromeState: Sendable, Equatable {
    public private(set) var profiles: [String: ChromeProfileState] = [:]
    private var connectionProfile: [Int: String] = [:]
    private var connectionBrowser: [Int: String] = [:]

    public init() {}

    /// Applies one message from a host connection. Returns true when anything visible changed.
    @discardableResult
    public mutating func apply(_ message: ChromeInbound, connection: Int, now: Date = Date()) -> Bool {
        if case .hostInfo(let browser) = message {
            connectionBrowser[connection] = browser
            guard let pid = connectionProfile[connection], var p = profiles[pid], p.browserBundleID != browser else { return false }
            p.browserBundleID = browser
            profiles[pid] = p
            return true
        }
        guard let pid = message.profileInstanceId else { return false }
        let before = profiles[pid]
        var p = before ?? ChromeProfileState(id: pid, label: "Chrome")
        if p.connection != connection {
            if let old = p.connection { connectionProfile[old] = nil }
            p.connection = connection
            p.lastFocusedAt = max(p.lastFocusedAt, now.timeIntervalSince1970 * 1000)
        }
        // A connection speaks for one profile; if it switches, the old profile loses it.
        if let other = connectionProfile[connection], other != pid {
            disconnect(profile: other)
        }
        connectionProfile[connection] = pid
        if let browser = connectionBrowser[connection] { p.browserBundleID = browser }
        if let label = message.profileLabel?.trimmingCharacters(in: .whitespaces), !label.isEmpty {
            p.label = label
        }
        switch message {
        case .hello(let h):
            p.extensionVersion = h.extensionVersion
            if let e = h.profileEmail?.trimmingCharacters(in: .whitespaces), !e.isEmpty { p.email = e }
        case .tabs(let t):
            p.tabs = t
            if let at = t.lastFocusedAt { p.lastFocusedAt = max(p.lastFocusedAt, at) }
        case .bookmarks(_, _, let items):
            p.bookmarks = items
        case .history(_, _, let items):
            p.history = items
        case .reply, .hostInfo, .unknown:
            break
        }
        profiles[pid] = p
        return before != p
    }

    /// The connection closed: forget which profile it was and drop that profile's tabs.
    @discardableResult
    public mutating func disconnect(_ connection: Int) -> Bool {
        connectionBrowser[connection] = nil
        guard let pid = connectionProfile.removeValue(forKey: connection) else { return false }
        guard profiles[pid]?.connection == connection else { return false }
        return disconnect(profile: pid)
    }

    @discardableResult
    private mutating func disconnect(profile pid: String) -> Bool {
        guard var p = profiles[pid] else { return false }
        if let c = p.connection, connectionProfile[c] == pid { connectionProfile[c] = nil }
        p.connection = nil
        p.tabs = nil
        profiles[pid] = p
        return true
    }

    public func profile(forConnection connection: Int) -> String? { connectionProfile[connection] }

    /// Connected profiles, most recently focused first.
    public var connectedProfiles: [ChromeProfileState] {
        profiles.values.filter(\.isConnected).sorted {
            ($0.lastFocusedAt, $1.id) > ($1.lastFocusedAt, $0.id)
        }
    }

    public var mostRecentProfile: ChromeProfileState? { connectedProfiles.first }

    /// The active tab of the focused (else last focused normal) window of the most recently
    /// focused profile.
    public func currentTab() -> (profile: ChromeProfileState, tab: ChromeTab)? {
        guard let p = mostRecentProfile, let snap = p.tabs else { return nil }
        let candidates = [snap.focusedWindowId, snap.lastFocusedWindowId].compactMap { $0 }
        for windowId in candidates {
            if let tab = snap.tabs.first(where: { $0.windowId == windowId && $0.active }) { return (p, tab) }
        }
        // Fall back to the most recently used active tab in a normal window.
        let normal = Set(snap.windows.filter { $0.type == "normal" }.map(\.windowId))
        let tab = snap.tabs.filter { $0.active && normal.contains($0.windowId) }
            .max { ($0.lastAccessed ?? 0) < ($1.lastAccessed ?? 0) }
        return tab.map { (p, $0) }
    }

    /// A normal window to move a tab into: the profile's last focused normal window, else any.
    public func targetNormalWindow(profile pid: String, excluding windowId: Int? = nil) -> Int? {
        guard let snap = profiles[pid]?.tabs else { return nil }
        let normal = snap.windows.filter { $0.type == "normal" && $0.windowId != windowId }
        if let last = snap.lastFocusedWindowId, normal.contains(where: { $0.windowId == last }) { return last }
        // Prefer the window holding the most recently used tab.
        let ids = Set(normal.map(\.windowId))
        let recent = snap.tabs.filter { ids.contains($0.windowId) }.max { ($0.lastAccessed ?? 0) < ($1.lastAccessed ?? 0) }
        return recent?.windowId ?? normal.first?.windowId
    }

    public func tab(profile pid: String, tabId: Int) -> (ChromeTab, ChromeWindow?)? {
        guard let snap = profiles[pid]?.tabs, let tab = snap.tabs.first(where: { $0.tabId == tabId }) else { return nil }
        return (tab, snap.windows.first { $0.windowId == tab.windowId })
    }
}
