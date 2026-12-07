import Foundation

@testable import ChromeSource

enum Fx {
    static func tab(
        _ id: Int, window: Int = 1, index: Int = 0, title: String = "", url: String, active: Bool = false,
        pinned: Bool = false, audible: Bool = false, lastAccessed: Double? = nil, favIconUrl: String? = nil
    ) -> ChromeTab {
        ChromeTab(
            tabId: id, windowId: window, index: index, title: title, url: url, favIconUrl: favIconUrl, active: active,
            pinned: pinned, audible: audible, lastAccessed: lastAccessed)
    }

    static func snapshot(
        _ profile: String, label: String = "Chrome", focused: Int? = nil, lastFocusedWindow: Int? = nil,
        lastFocusedAt: Double? = nil, windows: [ChromeWindow] = [ChromeWindow(windowId: 1)], tabs: [ChromeTab]
    ) -> ChromeInbound {
        .tabs(
            ChromeTabsSnapshot(
                profileInstanceId: profile, profileLabel: label, sentAt: 0, focusedWindowId: focused,
                lastFocusedWindowId: lastFocusedWindow, lastFocusedAt: lastFocusedAt, windows: windows, tabs: tabs))
    }

    static func history(_ profile: String, _ items: [(String, String, Double)]) -> ChromeInbound {
        .history(
            profileInstanceId: profile, profileLabel: nil,
            items: items.map { ChromeHistoryEntry(title: $0.0, url: $0.1, lastVisitTime: $0.2, visitCount: 1, typedCount: 0) })
    }

    static func bookmarks(_ profile: String, _ items: [(String, String)]) -> ChromeInbound {
        .bookmarks(profileInstanceId: profile, profileLabel: nil, items: items.map { ChromeBookmark(title: $0.0, url: $0.1) })
    }

    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
}
