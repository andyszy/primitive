import Foundation

// Wire messages. The JSON shapes are documented in Chrome/PROTOCOL.md.

public struct ChromeTab: Codable, Sendable, Equatable {
    public var tabId: Int
    public var windowId: Int
    public var index: Int
    public var title: String
    public var url: String
    public var favIconUrl: String?
    public var active: Bool
    public var pinned: Bool
    public var audible: Bool
    public var incognito: Bool
    /// Milliseconds since 1970.
    public var lastAccessed: Double?
    /// The tab group, -1 for none. Absent from helpers before 0.2.0.
    public var groupId: Int?

    public init(
        tabId: Int, windowId: Int, index: Int, title: String, url: String, favIconUrl: String? = nil,
        active: Bool = false, pinned: Bool = false, audible: Bool = false, incognito: Bool = false,
        lastAccessed: Double? = nil, groupId: Int? = nil
    ) {
        self.groupId = groupId
        self.tabId = tabId
        self.windowId = windowId
        self.index = index
        self.title = title
        self.url = url
        self.favIconUrl = favIconUrl
        self.active = active
        self.pinned = pinned
        self.audible = audible
        self.incognito = incognito
        self.lastAccessed = lastAccessed
    }
}

public struct ChromeWindow: Codable, Sendable, Equatable {
    public var windowId: Int
    public var focused: Bool
    /// "normal", "popup", "app".
    public var type: String
    /// "normal", "minimized", "maximized", "fullscreen".
    public var state: String
    public var incognito: Bool

    public init(windowId: Int, focused: Bool = false, type: String = "normal", state: String = "normal", incognito: Bool = false) {
        self.windowId = windowId
        self.focused = focused
        self.type = type
        self.state = state
        self.incognito = incognito
    }
}

public struct ChromeTabsSnapshot: Codable, Sendable, Equatable {
    public var profileInstanceId: String
    public var profileLabel: String?
    public var sentAt: Double?
    public var focusedWindowId: Int?
    public var lastFocusedWindowId: Int?
    /// When a window of this profile last took focus, ms since 1970.
    public var lastFocusedAt: Double?
    public var windows: [ChromeWindow]
    public var tabs: [ChromeTab]

    public init(
        profileInstanceId: String, profileLabel: String? = nil, sentAt: Double? = nil, focusedWindowId: Int? = nil,
        lastFocusedWindowId: Int? = nil, lastFocusedAt: Double? = nil, windows: [ChromeWindow], tabs: [ChromeTab]
    ) {
        self.profileInstanceId = profileInstanceId
        self.profileLabel = profileLabel
        self.sentAt = sentAt
        self.focusedWindowId = focusedWindowId
        self.lastFocusedWindowId = lastFocusedWindowId
        self.lastFocusedAt = lastFocusedAt
        self.windows = windows
        self.tabs = tabs
    }
}

public struct ChromeHistoryEntry: Codable, Sendable, Equatable {
    public var title: String
    public var url: String
    public var lastVisitTime: Double?
    public var visitCount: Int?
    public var typedCount: Int?

    public init(title: String, url: String, lastVisitTime: Double? = nil, visitCount: Int? = nil, typedCount: Int? = nil) {
        self.title = title
        self.url = url
        self.lastVisitTime = lastVisitTime
        self.visitCount = visitCount
        self.typedCount = typedCount
    }
}

public struct ChromeBookmark: Codable, Sendable, Equatable {
    public var title: String
    public var url: String
    public init(title: String, url: String) {
        self.title = title
        self.url = url
    }
}

public struct ChromeHello: Codable, Sendable, Equatable {
    public var profileInstanceId: String
    public var profileLabel: String?
    /// The Google account the profile is signed in to (helper 0.3.0+).
    public var profileEmail: String?
    public var extensionVersion: String?
    public var incognitoAllowed: Bool?
}

public struct ChromeReply: Codable, Sendable, Equatable {
    public struct Tab: Codable, Sendable, Equatable {
        public var tabId: Int?
        public var windowId: Int?
        public var title: String
        public var url: String
    }
    public var id: String
    public var ok: Bool
    public var error: String?
    public var tab: Tab?
    public var windowId: Int?
    /// `openTab` (0.2.0+): the new tab.
    public var tabId: Int?
    /// `groupTabWith`: the group the tab joined.
    public var groupId: Int?
    /// `reloadSelf`: the version about to reload.
    public var version: String?

    /// The extension's answer when the target isn't in its profile.
    public var isNotFound: Bool { !ok && error == "notFound" }
}

/// Anything the extension sends.
public enum ChromeInbound: Sendable, Equatable {
    case hello(ChromeHello)
    case tabs(ChromeTabsSnapshot)
    case bookmarks(profileInstanceId: String, profileLabel: String?, items: [ChromeBookmark])
    case history(profileInstanceId: String, profileLabel: String?, items: [ChromeHistoryEntry])
    case reply(ChromeReply)
    /// From the native host, not the extension: the browser that started it (Chrome, Arc, …).
    case hostInfo(browserBundleID: String)
    case unknown(String)

    public var profileInstanceId: String? {
        switch self {
        case .hello(let h): h.profileInstanceId
        case .tabs(let t): t.profileInstanceId
        case .bookmarks(let id, _, _), .history(let id, _, _): id
        case .reply, .hostInfo, .unknown: nil
        }
    }

    public var profileLabel: String? {
        switch self {
        case .hello(let h): h.profileLabel
        case .tabs(let t): t.profileLabel
        case .bookmarks(_, let l, _), .history(_, let l, _): l
        case .reply, .hostInfo, .unknown: nil
        }
    }
}

extension ChromeInbound: Decodable {
    private enum Keys: String, CodingKey { case type, profileInstanceId, profileLabel, items, browserBundleID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "hello": self = .hello(try ChromeHello(from: decoder))
        case "tabs": self = .tabs(try ChromeTabsSnapshot(from: decoder))
        case "bookmarks":
            self = .bookmarks(
                profileInstanceId: try c.decode(String.self, forKey: .profileInstanceId),
                profileLabel: try c.decodeIfPresent(String.self, forKey: .profileLabel),
                items: try c.decode([ChromeBookmark].self, forKey: .items))
        case "history":
            self = .history(
                profileInstanceId: try c.decode(String.self, forKey: .profileInstanceId),
                profileLabel: try c.decodeIfPresent(String.self, forKey: .profileLabel),
                items: try c.decode([ChromeHistoryEntry].self, forKey: .items))
        case "reply": self = .reply(try ChromeReply(from: decoder))
        case "hostInfo": self = .hostInfo(browserBundleID: try c.decode(String.self, forKey: .browserBundleID))
        default: self = .unknown(type)
        }
    }

    public static func decode(_ data: Data) throws -> ChromeInbound {
        try JSONDecoder().decode(ChromeInbound.self, from: data)
    }
}

/// A command for the extension. Every command gets a `reply` with the same id.
public enum ChromeCommand: Sendable, Equatable {
    case activateTab(tabId: Int, windowId: Int)
    case navigateActiveTab(url: String)
    case openTab(url: String, active: Bool)
    case closeTab(tabId: Int)
    case moveTabToNewWindow(tabId: Int, popup: Bool)
    case moveTabToWindow(tabId: Int, windowId: Int)
    case getActiveTab
    case resync
    /// Moves `tabId` into the tab group of `anchorTabId` (into its window first if needed).
    /// Only the profile that has the anchor acts; the others reply `notFound`.
    case groupTabWith(tabId: Int, anchorTabId: Int)
    case ungroupTab(tabId: Int)
    /// `chrome.runtime.reload()`, after the reply.
    case reloadSelf

    struct Wire: Encodable {
        var type = "command"
        var id: String
        var name: String
        var tabId: Int?
        var windowId: Int?
        var url: String?
        var active: Bool?
        var popup: Bool?
        var anchorTabId: Int?
    }

    public func encoded(id: String) -> Data {
        var w = Wire(id: id, name: "")
        switch self {
        case .activateTab(let t, let win): (w.name, w.tabId, w.windowId) = ("activateTab", t, win)
        case .navigateActiveTab(let u): (w.name, w.url) = ("navigateActiveTab", u)
        case .openTab(let u, let a): (w.name, w.url, w.active) = ("openTab", u, a)
        case .closeTab(let t): (w.name, w.tabId) = ("closeTab", t)
        case .moveTabToNewWindow(let t, let p): (w.name, w.tabId, w.popup) = ("moveTabToNewWindow", t, p)
        case .moveTabToWindow(let t, let win): (w.name, w.tabId, w.windowId) = ("moveTabToWindow", t, win)
        case .getActiveTab: w.name = "getActiveTab"
        case .resync: w.name = "resync"
        case .groupTabWith(let t, let a): (w.name, w.tabId, w.anchorTabId) = ("groupTabWith", t, a)
        case .ungroupTab(let t): (w.name, w.tabId) = ("ungroupTab", t)
        case .reloadSelf: w.name = "reloadSelf"
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Put "type" first so the host can read it without parsing.
        let body = (try? encoder.encode(w)) ?? Data("{}".utf8)
        return Self.typeFirst(body)
    }

    /// Re-emits a sorted-keys object with `"type":"command"` moved to the front.
    static func typeFirst(_ body: Data) -> Data {
        var text = String(decoding: body, as: UTF8.self)
        text = text.replacingOccurrences(of: ",\"type\":\"command\"", with: "")
        text = text.replacingOccurrences(of: "\"type\":\"command\",", with: "")
        text.removeFirst()  // "{"
        return Data(("{\"type\":\"command\"," + text).utf8)
    }
}
