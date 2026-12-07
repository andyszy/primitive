import Foundation
import LightspeedCore

@testable import LightspeedEngine

/// A fixed "now" so tests never read a clock.
let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

func minutesAgo(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }

/// The sketch's data set (sketches/a2-omnibox.html), about 70 items.
/// `mru` is "minutes since last focused" in the sketch; items with one go in the MRU list in that order.
struct Fixture {
    var items: [Item] = []
    private var mruMinutes: [(ItemID, Double, Int)] = []

    var mru: [ItemID] { mruMinutes.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0) }
    var snapshot: Snapshot { Snapshot(items: items, mru: mru) }

    func item(_ title: String) -> Item {
        guard let it = items.first(where: { $0.title == title }) else { fatalError("no fixture item \(title)") }
        return it
    }

    private mutating func add(_ item: Item, mru: Double?) {
        if let mru { mruMinutes.append((item.id, mru, items.count)) }
        items.append(item)
    }

    mutating func tab(_ title: String, _ url: String, _ profile: String, _ mru: Double) {
        add(Item(id: ItemID(source: .chrome, key: "tab\(items.count)"), kind: .tab, title: title,
                 subtitle: String(url.split(separator: "/")[0]), keywords: [profile], badge: profile,
                 url: URL(string: "https://" + url)!, lastUsed: minutesAgo(mru), isOpen: true), mru: mru)
    }

    mutating func session(_ title: String, _ kind: String, _ path: String, _ status: ItemStatus, _ mru: Double) {
        add(Item(id: ItemID(source: .claude, key: "s\(items.count)"), kind: .session, title: title,
                 subtitle: path.isEmpty ? "Chat" : path, keywords: [kind], lastUsed: minutesAgo(mru),
                 status: status, isOpen: status != .idle), mru: mru)
    }

    mutating func window(_ title: String, _ app: String, _ mru: Double) {
        add(Item(id: ItemID(source: .windows, key: "w\(items.count)"), kind: .window, title: title,
                 subtitle: app, lastUsed: minutesAgo(mru), isOpen: true), mru: mru)
    }

    mutating func app(_ title: String, running: Bool, _ mru: Double?, _ keywords: String) {
        add(Item(id: ItemID(source: .apps, key: "a\(items.count)"), kind: .app, title: title,
                 keywords: keywords.split(separator: " ").map(String.init),
                 lastUsed: mru.map(minutesAgo), isOpen: running), mru: mru)
    }

    mutating func history(_ title: String, _ url: String, _ visited: Double) {
        add(Item(id: ItemID(source: .web, key: "h\(items.count)"), kind: .history, title: title,
                 subtitle: String(url.split(separator: "/")[0]), url: URL(string: "https://" + url)!,
                 lastUsed: minutesAgo(visited)), mru: nil)
    }

    mutating func bookmark(_ title: String, _ url: String, _ folder: String) {
        add(Item(id: ItemID(source: .web, key: "b\(items.count)"), kind: .bookmark, title: title,
                 subtitle: String(url.split(separator: "/")[0]), keywords: [folder],
                 url: URL(string: "https://" + url)!), mru: nil)
    }

    static let sketch: Fixture = {
        var f = Fixture()
        f.tab("Add omnibox scoping to launcher · Pull Request #412", "github.com/lightspeed-app/lightspeed/pull/412", "Work", 1)
        f.tab("Fix flaky auth test in CI · Pull Request #398", "github.com/acme/api/pull/398", "Work", 95)
        f.tab("lightspeed-app/lightspeed: Keyboard-first launcher", "github.com/lightspeed-app/lightspeed", "Work", 300)
        f.tab("Q1 Planning — Lightspeed roadmap", "docs.google.com/document/d/1qP3/edit", "Work", 22)
        f.tab("Launcher keyboard spec", "docs.google.com/document/d/8xKe/edit", "Work", 140)
        f.tab("LS-142 Tab scoping chip in search field", "linear.app/lightspeed/issue/LS-142", "Work", 9)
        f.tab("My issues · Linear", "linear.app/lightspeed/my-issues", "Work", 260)
        f.tab("NSPanel | Apple Developer Documentation", "developer.apple.com/documentation/appkit/nspanel", "Work", 180)
        f.tab("Enumerate windows with the Accessibility API - Stack Overflow", "stackoverflow.com/questions/7422666", "Work", 420)
        f.tab("Inbox (3) - andy@lightspeed.app - Gmail", "mail.google.com/mail/u/0/#inbox", "Work", 55)
        f.tab("Inbox (12) - Gmail", "mail.google.com/mail/u/1/#inbox", "Personal", 210)
        f.tab("Hacker News", "news.ycombinator.com", "Personal", 38)
        f.tab("Show HN: A keyboard-first window switcher for macOS", "news.ycombinator.com/item?id=46120331", "Personal", 41)
        f.tab("Raycast Store", "raycast.com/store", "Personal", 1500)
        f.tab("WWDC26: What’s new in AppKit - YouTube", "youtube.com/watch?v=kD8x2", "Personal", 2900)
        f.tab("Kalalau Trail, Kauai - AllTrails", "alltrails.com/trail/us/hawaii/kalalau-trail", "Personal", 3300)
        f.tab("Weekend plan - Google Docs", "docs.google.com/document/d/3mZa/edit", "Personal", 4100)

        f.session("Lightspeed launcher design", "Claude Code", "~/code/lightspeed", .running, 2)
        f.session("Refactor PanelController", "Claude Code", "~/code/lightspeed", .running, 6)
        f.session("Fix flaky auth test", "Claude Code", "~/code/api", .waiting, 12)
        f.session("Chrome tab enumeration via AppleScript", "Claude Code", "~/code/lightspeed", .waiting, 40)
        f.session("Debug Chrome profile detection", "Claude Code", "~/code/lightspeed", .idle, 150)
        f.session("Lightspeed menu bar icon", "Claude Code", "~/code/lightspeed", .idle, 700)
        f.session("Lightspeed settings window", "Claude Code", "~/code/lightspeed", .idle, 1600)
        f.session("Fuzzy ranking algorithm", "Claude Code", "~/code/lightspeed", .idle, 1320)
        f.session("Migrate Convex schema to v3", "Claude Code", "~/code/rabbit", .idle, 2880)
        f.session("Release notes for 0.4", "Claude Code", "~/code/lightspeed", .idle, 8600)
        f.session("Draft newsletter intro", "Chat", "", .idle, 1440)
        f.session("Explain AXUIElement focus rules", "Chat", "", .idle, 7200)
        f.session("Write onboarding copy", "Chat", "", .idle, 9800)

        f.window("Lightspeed — PanelController.swift", "Xcode", 0)
        f.window("lightspeed — zsh — 120×40", "Terminal", 14)
        f.window("api — npm test — 96×30", "Terminal", 118)
        f.window("#design — Slack", "Slack", 17)
        f.window("Lightspeed panel v3", "Figma", 30)
        f.window("Downloads", "Finder", 600)
        f.window("Launcher ideas", "Notes", 75)

        f.app("Google Chrome", running: true, 1, "browser")
        f.app("Claude", running: true, 2, "ai anthropic")
        f.app("Xcode", running: true, 0, "ide swift")
        f.app("Terminal", running: true, 14, "shell zsh")
        f.app("Slack", running: true, 17, "chat")
        f.app("Figma", running: true, 30, "design")
        f.app("Finder", running: true, 600, "files")
        f.app("Notes", running: true, 75, "")
        f.app("Messages", running: true, nil, "imessage sms")
        f.app("Safari", running: false, nil, "browser")
        f.app("Calendar", running: false, nil, "events")
        f.app("Linear", running: false, nil, "issues")
        f.app("Zed", running: false, nil, "editor")
        f.app("System Settings", running: false, nil, "preferences")
        f.app("Music", running: false, nil, "")
        f.app("Preview", running: false, nil, "pdf images")
        f.app("Activity Monitor", running: false, nil, "cpu memory")

        f.history("Swift Concurrency | Apple Developer Documentation", "developer.apple.com/documentation/swift/concurrency", 300)
        f.history("Releases · lightspeed-app/lightspeed", "github.com/lightspeed-app/lightspeed/releases", 1500)
        f.history("Linear Changelog", "linear.app/changelog", 2600)
        f.history("Lightspeed — keyboard-first launcher (localhost)", "localhost:3000", 90)
        f.history("Vercel — lightspeed-site deployments", "vercel.com/lightspeed/lightspeed-site/deployments", 720)
        f.history("Ask HN: How do you manage 200 open tabs?", "news.ycombinator.com/item?id=46098812", 4300)
        f.history("NSWorkspace | Apple Developer Documentation", "developer.apple.com/documentation/appkit/nsworkspace", 5000)
        f.bookmark("Lightspeed CI", "github.com/lightspeed-app/lightspeed/actions", "Work")
        f.bookmark("Team calendar", "calendar.google.com/calendar/u/0/r/week", "Work")
        f.bookmark("Design system — Figma", "figma.com/file/Lt7s/Lightspeed-Design-System", "Work")
        f.bookmark("Human Interface Guidelines: Panels", "developer.apple.com/design/human-interface-guidelines/panels", "Work")
        f.bookmark("Expense report", "docs.google.com/spreadsheets/d/9aQr/edit", "Work")
        return f
    }()
}

// MARK: - Small helpers

func item(_ title: String, kind: ItemKind = .window, key: String? = nil, subtitle: String? = nil,
          keywords: [String] = [], url: String? = nil, lastUsed: Date? = nil,
          status: ItemStatus? = nil, isOpen: Bool = true) -> Item
{
    Item(id: ItemID(source: "test", key: key ?? title), kind: kind, title: title, subtitle: subtitle,
         keywords: keywords, url: url.flatMap(URL.init(string:)), lastUsed: lastUsed, status: status, isOpen: isOpen)
}

func run(_ text: String, _ snapshot: Snapshot, scope: Scope = .all, mode: SummonMode = .global,
         maxRows: Int = Query.defaultMaxRows) -> Results
{
    search(Query(text: text, scope: scope, mode: mode, now: now, maxRows: maxRows), in: snapshot)
}

extension Results {
    /// Titles of every row, synthetic rows included.
    var titles: [String] { rows.map(\.item.title) }
    /// Rows that are real items (not "Open …", "Ask Claude", "Search Google", "Reload").
    var itemRows: [ResultRow] { rows.filter { $0.item.id.source != .web || $0.item.kind != .web } }
    var itemTitles: [String] { itemRows.map(\.item.title) }
}

/// The tier a single item gets for `text`, or nil when it does not match.
func tier(_ text: String, _ it: Item) -> MatchTier? {
    Matcher.match(PreparedItem(it), PreparedQuery(text))
}

/// The highlighted substrings of the first row's title.
func highlighted(_ row: ResultRow) -> [String] {
    row.titleMatchRanges.map { String(row.item.title[$0]) }
}
