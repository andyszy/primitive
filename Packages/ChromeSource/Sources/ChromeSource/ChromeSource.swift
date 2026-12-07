import AppKit
import ChromeWire
import Foundation
import LightspeedCore

public enum ChromeSourceError: Error, Sendable, Equatable {
    case notConnected
    case chromeNotRunning
    case timedOut
    case extensionError(String)
    case appleScript(Int)
}

public struct ChromeSourceConfiguration: Sendable {
    public var socketPath: String
    /// Read tabs with AppleScript while no extension is connected (only on `refreshNow()`).
    public var appleScriptFallback: Bool
    /// How long to wait for the extension to answer a command.
    public var commandTimeout: Duration

    public init(socketPath: String, appleScriptFallback: Bool = true, commandTimeout: Duration = .seconds(3)) {
        self.socketPath = socketPath
        self.appleScriptFallback = appleScriptFallback
        self.commandTimeout = commandTimeout
    }

    public static func standard() -> ChromeSourceConfiguration {
        ChromeSourceConfiguration(socketPath: UnixSocket.defaultPath())
    }
}

/// A connected Chrome profile, for settings and diagnostics.
public struct ChromeProfileInfo: Sendable, Equatable {
    public var id: String
    public var label: String
    public var tabCount: Int
    public var historyCount: Int
    public var bookmarkCount: Int
    public var extensionVersion: String?
}

/// Counts and timings, for diagnostics. Holds no titles or URLs.
public struct ChromeSourceDiagnostics: Sendable, Equatable {
    public var connections = 0
    public var connectedProfiles = 0
    public var tabs = 0
    public var history = 0
    public var bookmarks = 0
    public var appleScriptTabs = 0
    public var messagesReceived = 0
    public var bytesReceived = 0
    public var decodeFailures = 0
    public var snapshotsPublished = 0
    /// From `start()` to the first tab snapshot from any extension.
    public var millisToFirstTabSnapshot: Double?
    public var lastAppleScriptMillis: Double?
    public var appleScriptError: String?
    public var listenError: String?
    public init() {}
}

/// Open Chrome tabs, history and bookmarks.
///
/// The Lightspeed Helper extension pushes each profile's state through the native messaging
/// host to a Unix socket this source listens on, so the tab list is in memory before the
/// launcher opens. While no extension is connected, `refreshNow()` reads tabs with AppleScript.
public final class ChromeSource: Source {
    public let id: SourceID = .chrome
    public let displayName = "Chrome"
    public let snapshots: AsyncStream<[Item]>

    private let engine: Engine
    private let shared = SharedBox()

    struct Shared {
        var favicons: [ItemID: URL] = [:]
        var profiles: [ChromeProfileInfo] = []
        var tabWindows: [ItemID: Int] = [:]
        var profileHook: (@Sendable (ProfileChange, ChromeProfileInfo) -> Void)?
    }

    /// State the app reads synchronously (favicons, connected profiles).
    final class SharedBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Shared()
        func withLock<T>(_ body: (inout Shared) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }
    }

    public convenience init() {
        self.init(configuration: .standard())
    }

    public init(configuration: ChromeSourceConfiguration) {
        let (stream, continuation) = AsyncStream<[Item]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let shared = self.shared
        self.snapshots = stream
        self.engine = Engine(configuration: configuration, continuation: continuation) { favicons, profiles, windows in
            let (before, hook) = shared.withLock {
                let before = ($0.profiles, $0.profileHook)
                $0.favicons = favicons
                $0.profiles = profiles
                $0.tabWindows = windows
                return before
            }
            guard let report = hook else { return }
            let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let new = Set(profiles.map(\.id))
            for p in profiles {
                if let was = old[p.id] {
                    if was.extensionVersion != p.extensionVersion { report(.connected, p) }
                } else {
                    report(.connected, p)
                }
            }
            for p in before where !new.contains(p.id) { report(.disconnected, p) }
        }
    }

    public func start() async { await engine.start() }
    public func stop() async { await engine.stop() }

    public func diagnostics() async -> ChromeSourceDiagnostics { await engine.diagnostics }

    /// True while at least one extension is connected.
    public enum ProfileChange: Sendable { case connected, disconnected }
    /// Called once per Chrome profile whose helper connects (or reports a new version) or
    /// disconnects.
    public func onProfileChange(_ report: @escaping @Sendable (ProfileChange, ChromeProfileInfo) -> Void) {
        shared.withLock { $0.profileHook = report }
    }

    public var isConnected: Bool { shared.withLock { !$0.profiles.isEmpty } }

    /// Connected profiles, most recently focused first.
    public var connectedProfiles: [ChromeProfileInfo] { shared.withLock { $0.profiles } }

    /// The tab's own favicon URL as Chrome reported it (may be a data: or chrome:// URL).
    public func faviconURL(for item: Item) -> URL? { shared.withLock { $0.favicons[item.id] } }

    /// The Chrome window id of an extension tab (nil for AppleScript tabs and other items).
    public func windowID(for item: Item) -> Int? { shared.withLock { $0.tabWindows[item.id] } }

    /// The tab you're looking at in Chrome, from pushed state (no round trip). Falls back to
    /// AppleScript only when no extension is connected.
    public func currentTab() async -> (title: String, url: URL)? { await engine.currentTab() }

    /// Loads a URL in the current tab of the most recently focused profile.
    public func navigateCurrentTab(to url: URL) async throws { try await engine.navigateCurrentTab(to: url) }

    /// Opens a URL in a new tab of the most recently focused profile.
    public func openTab(_ url: URL, active: Bool = true) async throws { try await engine.openTab(url, active: active) }

    /// One profile's answer to a command sent to every connected profile.
    public struct ProfileReply: Sendable {
        public var profileID: String
        public var label: String
        public var version: String?
        /// nil when the command never got an answer (see `failure`).
        public var reply: ChromeReply?
        public var failure: String?
    }

    /// Sends a command to every connected profile and collects each answer (ok or not).
    public func broadcast(_ command: ChromeCommand) async -> [ProfileReply] { await engine.broadcast(command) }

    /// Opens a URL in a background tab of the most recently focused profile.
    /// The reply carries the new tab's id from helpers 0.2.0 and later.
    /// `profile`: a connected profile id; nil means the most recently focused one.
    public func openBackgroundTab(_ url: URL, profile: String? = nil) async throws -> ProfileReply {
        try await engine.openBackgroundTab(url, profile: profile)
    }

    /// Every connected profile's tabs as (tab id, group id), from the latest snapshots.
    public func tabGroups() async -> [String: [(tabId: Int, groupId: Int?)]] { await engine.tabGroups() }

    /// Which connected profile's latest snapshot has this tab, and the tab's group (nil from
    /// helpers before 0.2.0, -1 for none).
    public func locate(tabId: Int) async -> (profileID: String, groupId: Int?)? { await engine.locate(tabId: tabId) }

    /// Sends a command to one profile and returns its answer, ok or not.
    public func send(_ command: ChromeCommand, toProfile id: String) async throws -> ChromeReply {
        try await engine.sendRaw(command, profile: id)
    }

    /// The connected profile that reported this tab id, if any.
    public func profile(ofTab tabId: Int) -> String? {
        shared.withLock { s in
            for id in s.tabWindows.keys {
                if case .extensionTab(let pid, let t)? = ChromeItemMapper.ref(forKey: id.key), t == tabId { return pid }
            }
            return nil
        }
    }

    /// Closes an open tab.
    public func closeTab(_ item: Item) async throws { try await engine.closeTab(item) }

    /// Reads tabs with AppleScript if no extension is connected. Call when the launcher is shown,
    /// from a Task you don't wait on: the first run can sit behind macOS's Automation prompt.
    /// Calls made while one is running return at once.
    public func refreshNow() async { await engine.refreshAppleScript() }

    public func supportedActions(for item: Item) -> [ActionKind] {
        switch ChromeItemMapper.ref(forKey: item.id.key) {
        case .extensionTab? where item.kind == .tab: return [.activate, .openStandalone, .revealInNativeNav, .close]
        case .appleScript?: return [.activate, .close]
        default: return [.activate]
        }
    }

    public func perform(_ action: ActionKind, on item: Item) async throws {
        guard item.id.source == id else { throw SourceError.itemNotFound(item.id) }
        do {
            try await engine.perform(action, on: item)
        } catch let e as ChromeSourceError {
            throw SourceError.failed(Self.describe(e))
        }
    }

    static func describe(_ e: any Error) -> String {
        if let e = e as? ChromeSourceError { return describe(e) }
        return String(describing: e)
    }

    static func describe(_ e: ChromeSourceError) -> String {
        switch e {
        case .notConnected: "The Lightspeed Helper extension isn't connected."
        case .chromeNotRunning: "Chrome isn't running."
        case .timedOut: "Chrome didn't answer in time."
        case .extensionError(let s): "Chrome said: \(s)"
        case .appleScript(let n): "AppleScript error \(n). Check Lightspeed under Privacy & Security > Automation."
        }
    }

    /// Brings the browser (Google Chrome unless given another Chromium browser) to the front.
    @MainActor static func activateChrome(_ bundleID: String = ChromeItemMapper.bundleID) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate()
    }

    // MARK: - Engine

    actor Engine {
        private let configuration: ChromeSourceConfiguration
        private let continuation: AsyncStream<[Item]>.Continuation
        private let onPublish: @Sendable ([ItemID: URL], [ChromeProfileInfo], [ItemID: Int]) -> Void
        private var server: ChromeServer?
        private var eventTask: Task<Void, Never>?
        private var state = ChromeState()
        /// One reader per browser that has a profile, made on first use.
        private var profileColors: [String: ChromeProfileColors] = [:]
        private var appleScriptTabs: [AppleScriptTab] = []
        private var pending: [String: (connection: Int, continuation: CheckedContinuation<ChromeReply, Error>)] = [:]
        private var lastPublished: [Item]?
        private var startedAt: ContinuousClock.Instant?
        private let clock = ContinuousClock()
        private(set) var diagnostics = ChromeSourceDiagnostics()

        init(
            configuration: ChromeSourceConfiguration, continuation: AsyncStream<[Item]>.Continuation,
            onPublish: @escaping @Sendable ([ItemID: URL], [ChromeProfileInfo], [ItemID: Int]) -> Void
        ) {
            self.configuration = configuration
            self.continuation = continuation
            self.onPublish = onPublish
        }

        func start() {
            guard server == nil else { return }
            startedAt = clock.now
            let server = ChromeServer(path: configuration.socketPath)
            do {
                try server.start()
                diagnostics.listenError = nil
            } catch {
                diagnostics.listenError = String(describing: error)
            }
            self.server = server
            eventTask = Task { [weak self] in
                for await event in server.events { await self?.handle(event) }
            }
            publish(force: true)
        }

        func stop() {
            server?.stop()
            server = nil
            eventTask?.cancel()
            eventTask = nil
            for (_, p) in pending { p.continuation.resume(throwing: ChromeSourceError.notConnected) }
            pending = [:]
            state = ChromeState()
        }

        private func handle(_ event: ChromeServer.Event) {
            switch event {
            case .connected:
                diagnostics.connections = server?.connectionCount ?? 0
            case .closed(let c):
                diagnostics.connections = server?.connectionCount ?? 0
                for (id, p) in pending where p.connection == c {
                    pending[id] = nil
                    p.continuation.resume(throwing: ChromeSourceError.notConnected)
                }
                if state.disconnect(c) { publish() }
            case .message(let c, let data):
                diagnostics.messagesReceived += 1
                diagnostics.bytesReceived += data.count
                guard let message = try? ChromeInbound.decode(data) else {
                    diagnostics.decodeFailures += 1
                    return
                }
                if case .reply(let r) = message {
                    pending.removeValue(forKey: r.id)?.continuation.resume(returning: r)
                    return
                }
                if case .tabs = message, diagnostics.millisToFirstTabSnapshot == nil, let s = startedAt {
                    diagnostics.millisToFirstTabSnapshot = Self.millis(clock.now - s)
                }
                if state.apply(message, connection: c) {
                    if !state.connectedProfiles.isEmpty { appleScriptTabs = [] }
                    publish()
                }
            }
        }

        private func publish(force: Bool = false) {
            let items = ChromeItemMapper.items(
                from: state, appleScriptTabs: appleScriptTabs, profileColors: currentProfileColors())
            let connected = state.connectedProfiles
            diagnostics.connectedProfiles = connected.count
            diagnostics.tabs = items.count { $0.kind == .tab }
            diagnostics.history = items.count { $0.kind == .history }
            diagnostics.bookmarks = items.count { $0.kind == .bookmark }
            diagnostics.appleScriptTabs = connected.isEmpty ? appleScriptTabs.count : 0

            var favicons: [ItemID: URL] = [:]
            var windows: [ItemID: Int] = [:]
            for p in connected {
                for t in p.tabs?.tabs ?? [] {
                    let id = ItemID(source: .chrome, key: "\(p.id):\(t.tabId)")
                    windows[id] = t.windowId
                    if let s = t.favIconUrl, let u = URL(string: s) { favicons[id] = u }
                }
            }
            let infos = connected.map {
                ChromeProfileInfo(
                    id: $0.id, label: $0.label, tabCount: $0.tabs?.tabs.count ?? 0, historyCount: $0.history.count,
                    bookmarkCount: $0.bookmarks.count, extensionVersion: $0.extensionVersion)
            }
            onPublish(favicons, infos, windows)

            guard force || items != lastPublished else { return }
            lastPublished = items
            diagnostics.snapshotsPublished += 1
            continuation.yield(items)
        }

        private func currentProfileColors() -> [String: [String: UInt32]] {
            var out: [String: [String: UInt32]] = [:]
            for browser in Set(state.connectedProfiles.map(\.browser)) {
                let reader = profileColors[browser] ?? {
                    let r = ChromeProfileColors(
                        url: (ChromiumBrowsers.browser(bundleID: browser) ?? ChromiumBrowsers.chrome).localStateURL())
                    profileColors[browser] = r
                    return r
                }()
                out[browser] = reader.current()
            }
            return out
        }

        // MARK: Commands

        private func send(_ command: ChromeCommand, connection: Int) async throws -> ChromeReply {
            guard let server else { throw ChromeSourceError.notConnected }
            let id = UUID().uuidString
            let timeout = configuration.commandTimeout
            let reply: ChromeReply = try await withCheckedThrowingContinuation { c in
                pending[id] = (connection, c)
                guard server.send(command.encoded(id: id), to: connection) else {
                    pending[id] = nil
                    c.resume(throwing: ChromeSourceError.notConnected)
                    return
                }
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    await self?.expire(id)
                }
            }
            guard reply.ok else { throw ChromeSourceError.extensionError(reply.error ?? "unknown error") }
            return reply
        }

        /// Like `send`, but returns the reply even when it isn't ok.
        private func sendAny(_ command: ChromeCommand, connection: Int) async throws -> ChromeReply {
            do {
                return try await send(command, connection: connection)
            } catch ChromeSourceError.extensionError(let message) {
                return ChromeReply(id: "", ok: false, error: message)
            }
        }

        func sendRaw(_ command: ChromeCommand, profile pid: String) async throws -> ChromeReply {
            try await sendAny(command, connection: try connection(forProfile: pid))
        }

        func broadcast(_ command: ChromeCommand) async -> [ProfileReply] {
            var out: [ProfileReply] = []
            for p in state.connectedProfiles {
                guard let c = p.connection else { continue }
                var r = ProfileReply(profileID: p.id, label: p.label, version: p.extensionVersion)
                do { r.reply = try await sendAny(command, connection: c) } catch { r.failure = ChromeSource.describe(error) }
                out.append(r)
            }
            return out
        }

        func tabGroups() -> [String: [(tabId: Int, groupId: Int?)]] {
            var out: [String: [(tabId: Int, groupId: Int?)]] = [:]
            for p in state.connectedProfiles { out[p.id] = (p.tabs?.tabs ?? []).map { ($0.tabId, $0.groupId) } }
            return out
        }

        func locate(tabId: Int) -> (profileID: String, groupId: Int?)? {
            for p in state.connectedProfiles {
                if let t = p.tabs?.tabs.first(where: { $0.tabId == tabId }) { return (p.id, t.groupId) }
            }
            return nil
        }

        func openBackgroundTab(_ url: URL, profile: String?) async throws -> ProfileReply {
            let target = profile.flatMap { id in state.connectedProfiles.first { $0.id == id } } ?? (profile == nil ? state.mostRecentProfile : nil)
            guard let p = target, let c = p.connection else { throw ChromeSourceError.notConnected }
            var r = ProfileReply(profileID: p.id, label: p.label, version: p.extensionVersion)
            r.reply = try await sendAny(.openTab(url: url.absoluteString, active: false), connection: c)
            return r
        }

        private func expire(_ id: String) {
            pending.removeValue(forKey: id)?.continuation.resume(throwing: ChromeSourceError.timedOut)
        }

        private func connection(forProfile pid: String) throws -> Int {
            guard let c = state.profiles[pid]?.connection else { throw ChromeSourceError.notConnected }
            return c
        }

        func currentTab() async -> (title: String, url: URL)? {
            if let (_, tab) = state.currentTab() {
                return URL(string: tab.url).map { (tab.title, $0) }
            }
            guard state.connectedProfiles.isEmpty, configuration.appleScriptFallback,
                let front = try? await AppleScriptTabs.frontTab(), let url = URL(string: front.url)
            else { return nil }
            return (front.title, url)
        }

        func navigateCurrentTab(to url: URL) async throws {
            if let p = state.mostRecentProfile, let c = p.connection {
                _ = try await send(.navigateActiveTab(url: url.absoluteString), connection: c)
                await ChromeSource.activateChrome(p.browser)
            } else if configuration.appleScriptFallback {
                try await AppleScriptTabs.navigateFrontTab(to: url)
            } else {
                throw ChromeSourceError.notConnected
            }
        }

        func openTab(_ url: URL, active: Bool) async throws {
            if let p = state.mostRecentProfile, let c = p.connection {
                _ = try await send(.openTab(url: url.absoluteString, active: active), connection: c)
                if active { await ChromeSource.activateChrome(p.browser) }
            } else {
                try await Self.openWithChrome(url)
            }
        }

        func closeTab(_ item: Item) async throws {
            guard case .extensionTab(let pid, let tabId)? = ChromeItemMapper.ref(forKey: item.id.key) else {
                throw SourceError.unsupported(.activate)
            }
            _ = try await send(.closeTab(tabId: tabId), connection: try connection(forProfile: pid))
        }

        func perform(_ action: ActionKind, on item: Item) async throws {
            guard let ref = ChromeItemMapper.ref(forKey: item.id.key) else { throw SourceError.itemNotFound(item.id) }
            switch ref {
            case .history(let s), .bookmark(let s):
                guard action == .activate else { throw SourceError.unsupported(action) }
                guard let url = URL(string: s) else { throw SourceError.itemNotFound(item.id) }
                try await openTab(url, active: true)

            case .appleScript(let windowId, let index):
                switch action {
                case .activate: try await AppleScriptTabs.activate(windowId: windowId, index: index)
                case .close: try await AppleScriptTabs.close(windowId: windowId, index: index)
                default: throw SourceError.unsupported(action)
                }

            case .extensionTab(let pid, let tabId):
                let c = try connection(forProfile: pid)
                guard let (tab, window) = state.tab(profile: pid, tabId: tabId) else {
                    throw SourceError.itemNotFound(item.id)
                }
                switch action {
                case .close:
                    _ = try await send(.closeTab(tabId: tabId), connection: c)
                    return  // stays in the background: no activation
                case .activate:
                    _ = try await send(.activateTab(tabId: tabId, windowId: tab.windowId), connection: c)
                case .openStandalone:
                    _ = try await send(.moveTabToNewWindow(tabId: tabId, popup: true), connection: c)
                case .revealInNativeNav:
                    if window?.type == "normal" {
                        _ = try await send(.activateTab(tabId: tabId, windowId: tab.windowId), connection: c)
                    } else if let target = state.targetNormalWindow(profile: pid, excluding: tab.windowId) {
                        _ = try await send(.moveTabToWindow(tabId: tabId, windowId: target), connection: c)
                    } else {
                        _ = try await send(.moveTabToNewWindow(tabId: tabId, popup: false), connection: c)
                    }
                }
                await ChromeSource.activateChrome(state.profiles[pid]?.browser ?? ChromeItemMapper.bundleID)
            }
        }

        // MARK: AppleScript fallback

        private var appleScriptInFlight = false

        func refreshAppleScript() async {
            guard configuration.appleScriptFallback, state.connectedProfiles.isEmpty, !appleScriptInFlight else { return }
            appleScriptInFlight = true
            defer { appleScriptInFlight = false }
            let begin = clock.now
            let tabs: [AppleScriptTab]
            do {
                tabs = try await AppleScriptTabs.list()
                diagnostics.appleScriptError = nil
            } catch {
                tabs = []
                diagnostics.appleScriptError = String(describing: error)
            }
            diagnostics.lastAppleScriptMillis = Self.millis(clock.now - begin)
            // An extension may have connected while the script ran.
            guard state.connectedProfiles.isEmpty else { return }
            appleScriptTabs = tabs
            publish()
        }

        @MainActor static func openWithChrome(_ url: URL) async throws {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ChromeItemMapper.bundleID) else {
                throw ChromeSourceError.chromeNotRunning
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
        }

        private static func millis(_ d: Duration) -> Double {
            let c = d.components
            return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
        }
    }
}
