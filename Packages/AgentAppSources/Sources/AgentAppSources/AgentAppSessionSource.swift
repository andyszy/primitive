import CoreServices
import Foundation
import LightspeedCore

/// What one AI app needs to be a source: where its store is, how to read it, how to open a row.
public struct AgentAppConfig: Sendable {
    public var id: SourceID
    public var displayName: String
    public var bundleID: String
    /// Directories to watch; any change re-reads the store (debounced).
    public var watchPaths: [String]
    /// Reads the app's sessions. Runs off the main thread.
    public var load: @Sendable () throws -> [Item]
    /// The link that opens a session in its app.
    public var openURL: @Sendable (Item) -> URL?
}

/// A source over another app's local session store (ChatGPT, GitHub Copilot). Read-only.
/// Publishes a full snapshot on start and whenever a watched directory changes.
public final class AgentAppSessionSource: Source, @unchecked Sendable {
    public var id: SourceID { config.id }
    public var displayName: String { config.displayName }
    public let snapshots: AsyncStream<[Item]>

    private let config: AgentAppConfig
    private let continuation: AsyncStream<[Item]>.Continuation
    private let queue: DispatchQueue
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    private var last: [Item]?

    public init(_ config: AgentAppConfig) {
        self.config = config
        (snapshots, continuation) = AsyncStream<[Item]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        queue = DispatchQueue(label: "lightspeed.\(config.id.rawValue)", qos: .utility)
    }

    public func start() async {
        queue.async { [self] in
            guard stream == nil else { return }
            startWatching()
            refresh()
        }
    }

    public func stop() async {
        queue.sync {
            if let s = stream {
                FSEventStreamStop(s)
                FSEventStreamInvalidate(s)
                FSEventStreamRelease(s)
            }
            stream = nil
            pending?.cancel()
            pending = nil
        }
    }

    public func supportedActions(for item: Item) -> [ActionKind] { [.activate] }

    public func perform(_ action: ActionKind, on item: Item) async throws {
        guard item.id.source == id else { throw SourceError.itemNotFound(item.id) }
        guard action == .activate else { throw SourceError.unsupported(action) }
        guard let url = config.openURL(item) else { throw SourceError.failed("No link opens this session.") }
        let opened = await MainActor.run { NSWorkspaceOpen.open(url) }
        if !opened { throw SourceError.failed("\(config.displayName) did not open the session link.") }
    }

    // MARK: queue-confined

    private func refresh() {
        let items: [Item]
        do {
            items = try config.load()
        } catch {
            NSLog("Lightspeed %@: read failed: %@", config.id.rawValue, String(describing: error))
            if last == nil { last = []; continuation.yield([]) }
            return
        }
        guard items != last else { return }
        last = items
        continuation.yield(items)
    }

    private func schedule() {
        guard pending == nil else { return }
        let work = DispatchWorkItem { [self] in
            pending = nil
            refresh()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func startWatching() {
        let paths = config.watchPaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<AgentAppSessionSource>.fromOpaque(info).takeUnretainedValue().schedule()
        }
        guard let s = FSEventStreamCreate(
            nil, callback, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        else { return }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }
}

import AppKit

enum NSWorkspaceOpen {
    @MainActor static func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }
}
