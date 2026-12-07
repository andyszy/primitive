import AppKit
import LightspeedCore

/// Fake items so the shell is usable before the real sources land. App rows point at real
/// apps and launch them; every other row only logs. Delete when Composition.swift uses real sources.
final class DemoSource: Source, @unchecked Sendable {
    let id: SourceID = "demo"
    let displayName = "Demo"
    let snapshots: AsyncStream<[Item]>
    private let continuation: AsyncStream<[Item]>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: [Item].self, bufferingPolicy: .bufferingNewest(1))
        self.snapshots = stream
        self.continuation = continuation
    }

    func start() async { continuation.yield(Self.items(now: Date())) }
    func stop() async {}

    func supportedActions(for item: Item) -> [ActionKind] {
        switch item.kind {
        case .session, .tab: [.activate, .openStandalone, .revealInNativeNav]
        default: [.activate, .openStandalone]
        }
    }

    func perform(_ action: ActionKind, on item: Item) async throws {
        if item.kind == .app, case .bundleID(let bid) = item.icon,
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
        {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            if action == .openStandalone { cfg.createsNewApplicationInstance = false }
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            Log.notice("demo: opened app \(bid)")
            return
        }
        Log.notice("demo: \(action.rawValue) \(item.id) “\(item.title)” (no-op in demo)")
    }

    // MARK: data

    private static func ago(_ minutes: Double, _ now: Date) -> Date { now.addingTimeInterval(-minutes * 60) }

    static func items(now: Date) -> [Item] {
        func tab(_ key: String, _ title: String, _ url: String, profile: String, _ min: Double) -> Item {
            let u = URL(string: "https://" + url)!
            return Item(
                id: ItemID(source: "demo", key: "tab-" + key), kind: .tab, title: title,
                subtitle: u.host(), detail: "https://\(url) · \(profile) profile",
                keywords: [u.host() ?? "", profile], badge: profile, url: u,
                lastUsed: ago(min, now), isOpen: true, icon: .favicon(pageURL: u))
        }
        func session(_ key: String, _ title: String, path: String, _ status: ItemStatus, _ min: Double, _ last: String) -> Item {
            Item(
                id: ItemID(source: "demo", key: "session-" + key), kind: .session, title: title,
                subtitle: path, detail: last,
                keywords: ["claude", path, status == .waiting ? "waiting for you" : status.rawValue],
                lastUsed: ago(min, now), status: status, isOpen: status != .idle, icon: .symbol("sparkle"))
        }
        func window(_ key: String, _ title: String, app: String, bundle: String, _ min: Double) -> Item {
            Item(
                id: ItemID(source: "demo", key: "window-" + key), kind: .window, title: title,
                subtitle: app, keywords: [app], lastUsed: ago(min, now), isOpen: true, icon: .bundleID(bundle), bundleID: bundle)
        }
        func app(_ title: String, bundle: String, running: Bool, _ min: Double?, _ kw: [String] = []) -> Item {
            Item(
                id: ItemID(source: "demo", key: "app-" + bundle), kind: .app, title: title,
                subtitle: running ? "Running" : "Application", keywords: kw,
                lastUsed: min.map { ago($0, now) }, isOpen: running, icon: .bundleID(bundle), bundleID: bundle)
        }

        return [
            session("1", "Lightspeed launcher design", path: "~/code/lightspeed", .running, 2,
                    "Claude: Wiring the counts row to the tier ranker, then I’ll rerun the stability check."),
            session("2", "Fix flaky auth test", path: "~/code/api", .waiting, 12,
                    "Claude: Should I delete the retry wrapper, or keep it behind a flag for one release?"),
            session("3", "Chrome tab enumeration via AppleScript", path: "~/code/lightspeed", .waiting, 40,
                    "Claude: AppleScript is slow with 200+ tabs. Want me to try the CDP route instead?"),
            session("4", "Debug Chrome profile detection", path: "~/code/lightspeed", .idle, 150,
                    "You: Profile 2 shows up as “Default”, can you check Local State?"),
            session("5", "Release notes for 0.4", path: "~/code/lightspeed", .idle, 8600,
                    "You: Shorter, and lead with the Chrome profiles fix."),

            tab("1", "Add omnibox scoping to launcher · Pull Request #412", "github.com/lightspeed-app/lightspeed/pull/412", profile: "Work", 1),
            tab("2", "Q1 Planning — Lightspeed roadmap", "docs.google.com/document/d/1qP3/edit", profile: "Work", 22),
            tab("3", "LS-142 Tab scoping chip in search field", "linear.app/lightspeed/issue/LS-142", profile: "Work", 9),
            tab("4", "NSPanel | Apple Developer Documentation", "developer.apple.com/documentation/appkit/nspanel", profile: "Work", 180),
            tab("5", "Hacker News", "news.ycombinator.com", profile: "Personal", 38),
            tab("6", "Inbox (12) - Gmail", "mail.google.com/mail/u/1/#inbox", profile: "Personal", 210),
            tab("7", "Kalalau Trail, Kauai - AllTrails", "alltrails.com/trail/us/hawaii/kalalau-trail", profile: "Personal", 3300),

            window("1", "Lightspeed — PanelController.swift", app: "Xcode", bundle: "com.apple.dt.Xcode", 0.5),
            window("2", "lightspeed — zsh — 120×40", app: "Terminal", bundle: "com.apple.Terminal", 14),
            window("3", "Launcher ideas", app: "Notes", bundle: "com.apple.Notes", 75),
            window("4", "Downloads", app: "Finder", bundle: "com.apple.finder", 600),

            app("Google Chrome", bundle: "com.google.Chrome", running: true, 1, ["browser"]),
            app("Xcode", bundle: "com.apple.dt.Xcode", running: true, 3, ["ide", "swift"]),
            app("Terminal", bundle: "com.apple.Terminal", running: true, 14, ["shell", "zsh"]),
            app("Safari", bundle: "com.apple.Safari", running: false, nil, ["browser"]),
            app("Notes", bundle: "com.apple.Notes", running: true, 75),
            app("Calendar", bundle: "com.apple.iCal", running: false, nil, ["events"]),
            app("System Settings", bundle: "com.apple.systempreferences", running: false, nil, ["preferences"]),
            app("Messages", bundle: "com.apple.MobileSMS", running: false, nil, ["imessage", "sms"]),

            Item(
                id: ItemID(source: "demo", key: "history-1"), kind: .history,
                title: "Swift Concurrency | Apple Developer Documentation", subtitle: "developer.apple.com",
                url: URL(string: "https://developer.apple.com/documentation/swift/concurrency"),
                lastUsed: ago(300, now), icon: .favicon(pageURL: URL(string: "https://developer.apple.com")!)),
            Item(
                id: ItemID(source: "demo", key: "bookmark-1"), kind: .bookmark,
                title: "Lightspeed CI", subtitle: "github.com", badge: "Work",
                url: URL(string: "https://github.com/lightspeed-app/lightspeed/actions"),
                icon: .favicon(pageURL: URL(string: "https://github.com")!)),
        ]
    }
}
