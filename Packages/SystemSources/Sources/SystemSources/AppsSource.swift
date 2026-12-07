import AppKit
import Foundation
import LightspeedCore

/// Installed and running applications.
public final class AppsSource: Source, @unchecked Sendable {
    public let id: SourceID = .apps
    public let displayName = "Apps"
    public let snapshots: AsyncStream<[Item]>

    private let continuation: AsyncStream<[Item]>.Continuation
    private let queue = DispatchQueue(label: "lightspeed.apps", qos: .userInitiated)
    private let roots: [URL]
    private let debounce: TimeInterval

    // Everything below is confined to `queue`.
    private var started = false
    private var installed: [InstalledApp] = []
    private var mru = MRU<String>()
    private var tokens: [NSObjectProtocol] = []
    private var watcher: FSEventsWatcher?
    private var pendingPublish: DispatchWorkItem?
    private var pendingScan: DispatchWorkItem?

    public init(roots: [URL] = AppCatalog.defaultRoots(), debounce: TimeInterval = 0.1) {
        self.roots = roots
        self.debounce = debounce
        var c: AsyncStream<[Item]>.Continuation!
        snapshots = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { c = $0 }
        continuation = c
    }

    public func start() async {
        queue.async { [self] in
            guard !started else { return }
            started = true
            let nc = NSWorkspace.shared.notificationCenter
            for name in [
                NSWorkspace.didLaunchApplicationNotification,
                NSWorkspace.didTerminateApplicationNotification,
                NSWorkspace.didActivateApplicationNotification,
            ] {
                tokens.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                    self?.handle(note)
                })
            }
            let existing = roots.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
            watcher = FSEventsWatcher(paths: existing, latency: 1.0, queue: queue) { [weak self] in
                self?.scheduleScan()
            }
            seedRunning()
            installed = AppCatalog.scan(roots: roots)
            publish()
        }
    }

    public func stop() async {
        queue.sync {
            guard started else { return }
            started = false
            let nc = NSWorkspace.shared.notificationCenter
            tokens.forEach(nc.removeObserver)
            tokens = []
            watcher?.stop()
            watcher = nil
            pendingPublish?.cancel(); pendingPublish = nil
            pendingScan?.cancel(); pendingScan = nil
        }
    }

    public func supportedActions(for item: Item) -> [ActionKind] { item.isOpen ? [.activate, .close] : [.activate] }

    public func perform(_ action: ActionKind, on item: Item) async throws {
        guard case .appURL(let url) = item.icon else { throw SourceError.itemNotFound(item.id) }
        if action == .close {
            // Quit, as ⌘Q would: the app can still ask to save.
            let quit = await MainActor.run { () -> Bool in
                let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL }
                return !running.isEmpty && running.map { $0.terminate() }.contains(true)
            }
            if !quit { throw SourceError.failed("The app isn't running or wouldn't quit.") }
            return
        }
        guard action == .activate else { throw SourceError.unsupported(action) }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        } catch {
            throw SourceError.failed(error.localizedDescription)
        }
    }

    // MARK: queue-confined

    private func handle(_ note: Notification) {
        queue.async { [self] in
            guard started else { return }
            if note.name == NSWorkspace.didActivateApplicationNotification,
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.activationPolicy == .regular
            {
                mru.touch(Self.key(app), at: Date())
            }
            schedulePublish()
        }
    }

    private func schedulePublish() {
        guard pendingPublish == nil else { return }
        let work = DispatchWorkItem { [self] in
            pendingPublish = nil
            guard started else { return }
            seedRunning()
            publish()
        }
        pendingPublish = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func scheduleScan() {
        guard pendingScan == nil else { return }
        let work = DispatchWorkItem { [self] in
            pendingScan = nil
            guard started else { return }
            installed = AppCatalog.scan(roots: roots)
            publish()
        }
        pendingScan = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private static func key(_ app: NSRunningApplication) -> String {
        app.bundleIdentifier ?? app.bundleURL?.path ?? "pid\(app.processIdentifier)"
    }

    private func regularRunning() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
    }

    /// Running apps with no MRU entry get their launch date; the frontmost one gets now.
    private func seedRunning() {
        let front = NSWorkspace.shared.frontmostApplication
        for app in regularRunning() {
            mru.seedIfAbsent(Self.key(app), at: app.launchDate ?? .distantPast)
        }
        if let front, front.activationPolicy == .regular {
            mru.seedIfAbsent(Self.key(front), at: Date())
        }
    }

    private func publish() {
        var runningByKey: [String: NSRunningApplication] = [:]
        for app in regularRunning() { runningByKey[Self.key(app)] = app }

        var items: [Item] = []
        var covered = Set<String>()
        for app in installed {
            covered.insert(app.key)
            items.append(
                makeItem(key: app.key, bundleID: app.bundleID, name: app.name, url: app.url,
                         isOpen: runningByKey[app.key] != nil))
        }
        for (key, app) in runningByKey where !covered.contains(key) {
            guard let url = app.bundleURL else { continue }
            let name = app.localizedName ?? url.deletingPathExtension().lastPathComponent
            items.append(makeItem(key: key, bundleID: app.bundleIdentifier, name: name, url: url, isOpen: true))
        }
        mru.retain(covered.union(runningByKey.keys))
        continuation.yield(items)
    }

    private func makeItem(key: String, bundleID: String?, name: String, url: URL, isOpen: Bool) -> Item {
        Item(
            id: ItemID(source: .apps, key: key), kind: .app, title: name, subtitle: nil,
            keywords: AppCatalog.bundleIDKeyword(bundleID).map { [$0] } ?? [],
            lastUsed: mru.date(for: key), isOpen: isOpen, icon: .appURL(url), bundleID: bundleID)
    }
}
