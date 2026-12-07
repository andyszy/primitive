import AppKit
import Foundation
import LightspeedCore
import os

/// Messages carry only source ids, counts and error codes.
let scriptLog = Logger(subsystem: "dev.lightspeed.app", category: "scripted")

public enum ScriptError: Error, Sendable, Equatable {
    case appleScript(Int)

    /// -1743 not permitted, -1744 would require user consent.
    var isPermission: Bool {
        if case .appleScript(let n) = self { return n == -1743 || n == -1744 }
        return false
    }
    /// -1728 can't get the object, -1719 index out of range: the item is gone.
    var isMissing: Bool {
        if case .appleScript(let n) = self { return n == -1728 || n == -1719 }
        return false
    }
}

/// Everything that differs between apps: scripts and how to read their results. All pure.
struct ScriptConfig: Sendable {
    var id: SourceID
    var displayName: String
    var bundleID: String
    /// One script that returns the whole list in a few Apple events.
    var listScript: String
    /// Turns the script's result into rows. Runs on the AppleScript queue.
    var parse: @Sendable (NSAppleEventDescriptor) -> [Item]
    /// Script for an item key, or nil when the key is malformed.
    var activateScript: @Sendable (String) -> String?
    var closeScript: (@Sendable (String) -> String?)? = nil
    /// Notes: usually quit, so keep the last list instead of clearing it when the app isn't there.
    var keepsListWhenQuit = false
    /// Notes: showing a note may start Notes. Tabs can't exist without the app, so they don't.
    var mayLaunchToActivate = false
}

/// How a source talks to the system; replaced in tests so nothing runs AppleScript.
struct ScriptEnvironment: Sendable {
    var isRunning: @Sendable (String) -> Bool
    var now: @Sendable () -> Date
    var list: @Sendable (ScriptConfig) async throws -> [Item]
    var run: @Sendable (ScriptConfig, String) async throws -> Void
    var log: @Sendable (String) -> Void

    static let live = ScriptEnvironment(
        isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty },
        now: { Date() },
        list: { try await AppleScriptRunner.shared(for: $0.bundleID).run($0.listScript, $0.parse) },
        run: { c, s in try await AppleScriptRunner.shared(for: c.bundleID).run(s) { _ in () } },
        log: { scriptLog.notice("\($0, privacy: .public)") })
}

/// Serial AppleScript execution, one queue per app so a hung app can't block another.
final class AppleScriptRunner: @unchecked Sendable {
    nonisolated(unsafe) private static var runners: [String: AppleScriptRunner] = [:]
    private static let lock = NSLock()

    static func shared(for bundleID: String) -> AppleScriptRunner {
        lock.lock()
        defer { lock.unlock() }
        if let r = runners[bundleID] { return r }
        let r = AppleScriptRunner(label: "lightspeed.scripted.\(bundleID)")
        runners[bundleID] = r
        return r
    }

    private let queue: DispatchQueue
    private init(label: String) { queue = DispatchQueue(label: label) }

    func run<T: Sendable>(
        _ source: String, _ transform: @escaping @Sendable (NSAppleEventDescriptor) -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            queue.async {
                var error: NSDictionary?
                if let result = NSAppleScript(source: source)?.executeAndReturnError(&error) {
                    c.resume(returning: transform(result))
                } else {
                    c.resume(throwing: ScriptError.appleScript((error?[NSAppleScript.errorNumber] as? Int) ?? 0))
                }
            }
        }
    }
}

/// One AppleScript-backed source. It can't watch its app, so it reads when the launcher is
/// shown. It never launches the app to read, sends no Apple event when the app isn't running,
/// and never produces error rows: a refused permission just means an empty list.
public final class ScriptedSource: ShowRefreshable, @unchecked Sendable {
    public let id: SourceID
    public let displayName: String
    public let snapshots: AsyncStream<[Item]>

    let config: ScriptConfig
    private let env: ScriptEnvironment
    private let continuation: AsyncStream<[Item]>.Continuation
    private let lock = NSLock()
    private var reading = false
    private var last: [Item] = []
    private var blockedUntil: Date?
    private var loggedPermission = false
    private var lastErrorCode: Int?

    /// After a refused permission, wait this long before asking macOS again.
    static let permissionBackoff: TimeInterval = 60

    init(_ config: ScriptConfig, environment: ScriptEnvironment = .live) {
        self.config = config
        env = environment
        id = config.id
        displayName = config.displayName
        (snapshots, continuation) = AsyncStream.makeStream(of: [Item].self, bufferingPolicy: .bufferingNewest(1))
    }

    public func start() async { continuation.yield(locked { last }) }
    public func stop() async {}

    public func supportedActions(for item: Item) -> [ActionKind] {
        config.closeScript == nil ? [.activate] : [.activate, .close]
    }

    public func refreshOnShow() async {
        let go = locked { () -> Bool in
            if reading { return false }
            reading = true
            return true
        }
        guard go else { return }
        defer { locked { reading = false } }
        await refresh()
    }

    public func perform(_ action: ActionKind, on item: Item) async throws {
        let key = item.id.key
        let script: String?
        switch action {
        case .activate: script = config.activateScript(key)
        case .close: script = config.closeScript?(key)
        default: throw SourceError.unsupported(action)
        }
        if action == .close && config.closeScript == nil { throw SourceError.unsupported(action) }
        guard let script, config.mayLaunchToActivate || env.isRunning(config.bundleID) else {
            throw SourceError.itemNotFound(item.id)
        }
        do {
            try await env.run(config, script)
        } catch let e as ScriptError {
            if e.isMissing { throw SourceError.itemNotFound(item.id) }
            if e.isPermission { throw SourceError.permissionDenied(displayName) }
            throw SourceError.failed("\(displayName): AppleScript error \(e)")
        }
        if action == .close { await refresh() }
    }

    private func refresh() async {
        let now = env.now()
        if let until = locked({ blockedUntil }), now < until { return }
        guard env.isRunning(config.bundleID) else {
            if !config.keepsListWhenQuit { publish([]) }
            return
        }
        do {
            publish(try await env.list(config))
        } catch let e as ScriptError where e.isPermission {
            let first = locked { () -> Bool in
                blockedUntil = now.addingTimeInterval(Self.permissionBackoff)
                defer { loggedPermission = true }
                return !loggedPermission
            }
            if first { env.log("Lightspeed: \(config.id) Automation not permitted (code \(e))") }
            if !config.keepsListWhenQuit { publish([]) }
        } catch {
            // The app quit mid-read, timed out, or the script failed: keep what we have, and
            // log each new error code once (codes only).
            let code: Int = if case .appleScript(let n)? = error as? ScriptError { n } else { -1 }
            let isNew = locked { () -> Bool in
                defer { lastErrorCode = code }
                return lastErrorCode != code
            }
            if isNew { env.log("Lightspeed: \(config.id) list script failed (code \(code))") }
            return
        }
        locked { lastErrorCode = nil }
    }

    private func publish(_ items: [Item]) {
        let changed = locked { () -> Bool in
            if items == last { return false }
            last = items
            return true
        }
        if changed { continuation.yield(items) }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
