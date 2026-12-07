import CoreServices
import Foundation

/// File-level FSEvents on a few directories. Events are coalesced by FSEvents' own latency
/// (the debounce), then handed over as one batch of paths.
final class DirectoryWatcher: @unchecked Sendable {
    /// `paths` changed; `rescan` is true when FSEvents says it dropped events and the caller
    /// should look at everything again.
    typealias Handler = @Sendable (_ paths: [String], _ rescan: Bool) -> Void

    private let paths: [String]
    private let latency: TimeInterval
    private let handler: Handler
    private let queue = DispatchQueue(label: "lightspeed.claude-source.fsevents")
    // Touched only on `queue`.
    private var stream: FSEventStreamRef?

    init(paths: [String], latency: TimeInterval = 0.25, handler: @escaping Handler) {
        self.paths = paths
        self.latency = latency
        self.handler = handler
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    /// Starts watching. Returns false if FSEvents refused (for example, no existing paths).
    @discardableResult
    func start() -> Bool {
        queue.sync {
            guard stream == nil else { return true }
            let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
            guard !existing.isEmpty else { return false }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil, release: nil, copyDescription: nil
            )
            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagWatchRoot
            )
            guard
                let created = FSEventStreamCreate(
                    kCFAllocatorDefault, Self.callback, &context, existing as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
                )
            else { return false }
            FSEventStreamSetDispatchQueue(created, queue)
            guard FSEventStreamStart(created) else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
                return false
            }
            stream = created
            return true
        }
    }

    func stop() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private static let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
        guard let info else { return }
        let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
        let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
        let paths = (cfPaths as? [String]) ?? []
        let rescanMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
        )
        var rescan = false
        for i in 0..<count where eventFlags[i] & rescanMask != 0 {
            rescan = true
        }
        watcher.handler(paths, rescan)
    }
}
