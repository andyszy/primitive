import Foundation

/// Identifies a source of items ("claude", "chrome", "windows", "apps", "web").
public struct SourceID: Hashable, Sendable, Codable, RawRepresentable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let claude: SourceID = "claude"
    public static let chrome: SourceID = "chrome"
    public static let windows: SourceID = "windows"
    public static let apps: SourceID = "apps"
    public static let web: SourceID = "web"
}

/// Stable identity of one item: the source plus a key that source can resolve later
/// (a session id, a tab id, a window id, a bundle path).
public struct ItemID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let source: SourceID
    public let key: String
    public init(source: SourceID, key: String) {
        self.source = source
        self.key = key
    }
    public var description: String { "\(source.rawValue):\(key)" }
}

/// What a row is. Drives the type label and the scope chips.
public enum ItemKind: String, Sendable, Codable, CaseIterable {
    case window
    case tab
    case session
    case app
    case history
    case bookmark
    /// Synthetic rows made by the engine: "Open <url>", "Ask Claude", "Search Google".
    case web
}

/// Live state of an item, where the source knows it (Claude sessions today).
public enum ItemStatus: String, Sendable, Codable {
    case running
    case waiting
    case idle
}

/// Where the UI should get an icon. The engine never loads images.
public enum ItemIcon: Hashable, Sendable, Codable {
    case bundleID(String)
    case appURL(URL)
    case favicon(pageURL: URL)
    case symbol(String)
    case none
}

/// One searchable thing. Pure value; sources publish arrays of these.
public struct Item: Identifiable, Hashable, Sendable, Codable {
    public var id: ItemID
    public var kind: ItemKind
    /// Primary text, matched first.
    public var title: String
    /// Quiet text after the title: host, project path, app name.
    public var subtitle: String?
    /// One extra line shown only when the row is selected: last message, full URL.
    public var detail: String?
    /// Extra searchable words that are not shown as the title: host, path, status words.
    public var keywords: [String]
    /// Small label such as a Chrome profile name.
    public var badge: String?
    /// The badge's color as 0xRRGGBB (a Chrome profile's color), when the source knows it.
    public var badgeColor: UInt32?
    /// For tabs, history, bookmarks and web rows.
    public var url: URL?
    /// Last time the user used this item, if known. Drives recency ordering.
    public var lastUsed: Date?
    public var status: ItemStatus?
    /// True when the item is open right now (a window, an open tab, a running app or session).
    public var isOpen: Bool
    public var icon: ItemIcon
    /// Bundle id of the app that owns this item (a window's app, the app itself), when known.
    public var bundleID: String?
    /// For pages: how often the browser says the user visited this URL, and how often they typed it.
    public var visitCount: Int?
    public var typedCount: Int?

    public init(
        id: ItemID,
        kind: ItemKind,
        title: String,
        subtitle: String? = nil,
        detail: String? = nil,
        keywords: [String] = [],
        badge: String? = nil,
        badgeColor: UInt32? = nil,
        url: URL? = nil,
        lastUsed: Date? = nil,
        status: ItemStatus? = nil,
        isOpen: Bool = false,
        icon: ItemIcon = .none,
        bundleID: String? = nil,
        visitCount: Int? = nil,
        typedCount: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.keywords = keywords
        self.badge = badge
        self.badgeColor = badgeColor
        self.url = url
        self.lastUsed = lastUsed
        self.status = status
        self.isOpen = isOpen
        self.icon = icon
        self.bundleID = bundleID
        self.visitCount = visitCount
        self.typedCount = typedCount
    }
}
