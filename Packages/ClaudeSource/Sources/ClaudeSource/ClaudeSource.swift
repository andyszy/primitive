import AppKit
import Foundation
import LightspeedCore

/// Counts and timings, for diagnostics. Holds no titles or paths.
public struct ClaudeSourceDiagnostics: Sendable, Equatable {
    public var visibleSessions = 0
    public var titledSessions = 0
    public var hiddenArchived = 0
    public var liveProcesses = 0
    public var waiting = 0
    public var coldLoadMillis: Double?
    public var lastRefreshMillis: Double?
    public var snapshotsPublished = 0
    public var store = ClaudeSessionStoreStats()
    public init() {}
}

/// Claude Code-tab and Cowork sessions, with live status from running CLI processes.
public final class ClaudeSource: Source {
    public let id: SourceID = .claude
    public let displayName = "Claude"
    public let snapshots: AsyncStream<[Item]>

    private let continuation: AsyncStream<[Item]>.Continuation
    private let engine: Engine

    /// Uses the real directories and the active account.
    public convenience init() {
        self.init(configuration: .standard())
    }

    public init(
        configuration: ClaudeSessionStoreConfiguration,
        homeDirectory: String = NSHomeDirectory(),
        appURL: URL = URL(fileURLWithPath: "/Applications/Claude.app"),
        debounce: TimeInterval = 0.25
    ) {
        let (stream, continuation) = AsyncStream<[Item]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.snapshots = stream
        self.continuation = continuation
        let icon: LightspeedCore.ItemIcon = ClaudeAppConfig.bundleIdentifier(appURL: appURL).map(LightspeedCore.ItemIcon.bundleID) ?? .none
        self.engine = Engine(
            configuration: configuration,
            mapper: ClaudeItemMapper(homeDirectory: homeDirectory, icon: icon),
            continuation: continuation,
            debounce: debounce
        )
    }

    public func start() async {
        await engine.start()
    }

    public func stop() async {
        await engine.stop()
    }

    public func diagnostics() async -> ClaudeSourceDiagnostics {
        await engine.diagnostics
    }

    public func supportedActions(for item: Item) -> [ActionKind] {
        [.activate, .revealInNativeNav]
    }

    public func perform(_ action: ActionKind, on item: Item) async throws {
        guard item.id.source == id else { throw SourceError.itemNotFound(item.id) }
        let sessionId = item.id.key
        let known = await engine.kind(ofSessionId: sessionId)
        let kind = known ?? (item.keywords.contains("cowork") ? .cowork : .code)
        guard let url = Self.url(for: action, sessionId: sessionId, kind: kind, isArchived: item.keywords.contains("archived")) else {
            throw SourceError.unsupported(action)
        }
        let opened = await MainActor.run { NSWorkspace.shared.open(url) }
        if !opened { throw SourceError.failed("The Claude app did not open the session link.") }
    }

    /// The deep link for an action, or nil when the action isn't supported.
    public static func url(for action: ActionKind, sessionId: String, kind: ClaudeSessionKind, isArchived: Bool = false) -> URL? {
        guard let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/", "?", "&", "="])) else {
            return nil
        }
        switch (action, kind) {
        case (.openStandalone, _), (.close, _):
            return nil
        case (_, .cowork):
            return URL(string: "claude://claude.ai/cowork/\(encoded)")
        case (.activate, .code) where !isArchived:
            // The app's canonical link for a Code session.
            return URL(string: "claude://code/continue?session=\(encoded)")
        case (.activate, .code), (.revealInNativeNav, .code):
            return URL(string: "claude://claude.ai/epitaxy/\(encoded)")
        }
    }

    // MARK: - Engine

    /// Owns the store and the watcher. Runs off the main actor.
    actor Engine {
        private let store: ClaudeSessionStore
        private let mapper: ClaudeItemMapper
        private let continuation: AsyncStream<[Item]>.Continuation
        private let debounce: TimeInterval
        private var watcher: DirectoryWatcher?
        private var eventTask: Task<Void, Never>?
        private(set) var diagnostics = ClaudeSourceDiagnostics()
        private var started = false

        init(
            configuration: ClaudeSessionStoreConfiguration,
            mapper: ClaudeItemMapper,
            continuation: AsyncStream<[Item]>.Continuation,
            debounce: TimeInterval
        ) {
            self.store = ClaudeSessionStore(configuration: configuration)
            self.mapper = mapper
            self.continuation = continuation
            self.debounce = debounce
        }

        func kind(ofSessionId id: String) -> ClaudeSessionKind? {
            store.kind(ofSessionId: id)
        }

        func start() {
            guard !started else { return }
            started = true

            let clock = ContinuousClock()
            let begin = clock.now
            let snapshot = store.load()
            diagnostics.coldLoadMillis = Self.millis(clock.now - begin)
            publish(snapshot)

            let (events, eventContinuation) = AsyncStream<([String], Bool)>.makeStream()
            let watcher = DirectoryWatcher(paths: store.watchedDirectories, latency: debounce) { paths, rescan in
                eventContinuation.yield((paths, rescan))
            }
            watcher.start()
            self.watcher = watcher
            eventTask = Task { [weak self] in
                for await (paths, rescan) in events {
                    await self?.handle(paths: paths, rescan: rescan)
                }
            }
        }

        func stop() {
            watcher?.stop()
            watcher = nil
            eventTask?.cancel()
            eventTask = nil
            started = false
        }

        private func handle(paths: [String], rescan: Bool) {
            guard started else { return }
            let clock = ContinuousClock()
            let begin = clock.now
            let snapshot = rescan ? store.load() : store.refresh(changedPaths: paths)
            diagnostics.lastRefreshMillis = Self.millis(clock.now - begin)
            publish(snapshot)
        }

        private var lastPublished: [Item]?

        private func publish(_ snapshot: ClaudeSessionSnapshot) {
            let items = mapper.items(from: snapshot)
            diagnostics.visibleSessions = snapshot.sessions.count
            diagnostics.titledSessions = snapshot.sessions.filter { $0.nonEmptyTitle != nil }.count
            diagnostics.hiddenArchived = snapshot.hiddenArchivedCount
            diagnostics.liveProcesses = snapshot.live.count
            diagnostics.waiting = snapshot.waiting.count
            diagnostics.store = store.stats
            // Events for files we ignore (temp files, indexes) change nothing; don't republish.
            guard items != lastPublished else { return }
            lastPublished = items
            diagnostics.snapshotsPublished += 1
            continuation.yield(items)
        }

        private static func millis(_ d: Duration) -> Double {
            let c = d.components
            return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
        }
    }
}
