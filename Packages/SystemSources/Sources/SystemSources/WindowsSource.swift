import AppKit
import ApplicationServices
import Foundation
import LightspeedCore

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

private let axCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    Unmanaged<WindowsSource>.fromOpaque(refcon).takeUnretainedValue()
        .handleAX(element: element, notification: notification as String)
}

/// Open windows of regular apps. Needs Accessibility; never prompts for it.
public final class WindowsSource: Source, @unchecked Sendable {
    public let id: SourceID = .windows
    public let displayName = "Windows"
    public let snapshots: AsyncStream<[Item]>

    /// Counts from the most recent refresh, for diagnostics.
    public struct Diagnostics: Sendable, Equatable {
        public var cgCandidates = 0
        public var cgOnScreen = 0
        public var axWindows = 0
        public var published = 0
        public var minimized = 0
    }

    private let continuation: AsyncStream<[Item]>.Continuation
    private let queue = DispatchQueue(label: "lightspeed.windows", qos: .userInitiated)
    private let debounce: TimeInterval
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let flags = NSLock()
    private var _needsAccessibility = false
    private var _diagnostics = Diagnostics()

    /// True when the last refresh found Accessibility not granted (list is empty then).
    public var needsAccessibility: Bool { flags.withLock { _needsAccessibility } }
    public var diagnostics: Diagnostics { flags.withLock { _diagnostics } }

    // Confined to `queue`.
    private var started = false
    private var startDate = Date()
    private var mru = MRU<String>()
    private var tokens: [NSObjectProtocol] = []
    private var observers: [pid_t: AXObserver] = [:]
    private var registeredWindows = Set<String>()
    private var pending: DispatchWorkItem?

    public init(debounce: TimeInterval = 0.1) {
        self.debounce = max(debounce, 0.1)
        var c: AsyncStream<[Item]>.Continuation!
        snapshots = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { c = $0 }
        continuation = c
    }

    public func start() async {
        queue.async { [self] in
            guard !started else { return }
            started = true
            startDate = Date()
            let nc = NSWorkspace.shared.notificationCenter
            for name in [
                NSWorkspace.didLaunchApplicationNotification,
                NSWorkspace.didTerminateApplicationNotification,
                NSWorkspace.didActivateApplicationNotification,
            ] {
                tokens.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                    self?.handleWorkspace(note)
                })
            }
            refresh()
        }
    }

    public func stop() async {
        queue.sync {
            guard started else { return }
            started = false
            let nc = NSWorkspace.shared.notificationCenter
            tokens.forEach(nc.removeObserver)
            tokens = []
            for (_, obs) in observers {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            }
            observers = [:]
            registeredWindows = []
            pending?.cancel(); pending = nil
        }
    }

    public func supportedActions(for item: Item) -> [ActionKind] { [.activate, .close] }

    /// Reads the windows again shortly (debounced). Used right after Accessibility is granted.
    public func refreshSoon() { schedule() }

    public func perform(_ action: ActionKind, on item: Item) async throws {
        if action == .close { return try await close(item) }
        guard action == .activate else { throw SourceError.unsupported(action) }
        let parts = item.id.key.split(separator: ":")
        guard parts.count == 2, let pidInt = Int32(parts[0]), let wid = UInt32(parts[1]) else {
            throw SourceError.itemNotFound(item.id)
        }
        guard AXIsProcessTrusted() else {
            throw SourceError.permissionDenied("Accessibility access is required to raise windows.")
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard let element = Self.axWindows(pid: pidInt).first(where: { Self.windowID($0) == wid }) else {
                    cont.resume(throwing: SourceError.itemNotFound(item.id))
                    return
                }
                if Self.bool(element, kAXMinimizedAttribute) == true {
                    AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
                mru.touch(item.id.key, at: Date())
                cont.resume()
            }
        }
        await MainActor.run {
            if let app = NSRunningApplication(processIdentifier: pidInt) {
                if !app.activate() {
                    _ = app.activate(options: [.activateAllWindows])
                }
            }
        }
        schedule()
    }

    /// Presses the window's close button, as a click on it would (the app may ask to save).
    private func close(_ item: Item) async throws {
        let parts = item.id.key.split(separator: ":")
        guard parts.count == 2, let pidInt = Int32(parts[0]), let wid = UInt32(parts[1]) else {
            throw SourceError.itemNotFound(item.id)
        }
        guard AXIsProcessTrusted() else {
            throw SourceError.permissionDenied("Accessibility access is required to close windows.")
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard let element = Self.axWindows(pid: pidInt).first(where: { Self.windowID($0) == wid }) else {
                    cont.resume(throwing: SourceError.itemNotFound(item.id))
                    return
                }
                var button: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button) == .success,
                    let button, CFGetTypeID(button) == AXUIElementGetTypeID()
                else {
                    cont.resume(throwing: SourceError.failed("This window has no close button."))
                    return
                }
                let err = AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
                if err == .success { cont.resume() } else { cont.resume(throwing: SourceError.failed("Close failed (\(err.rawValue)).")) }
            }
        }
        schedule()
    }

    // MARK: notifications

    private func handleWorkspace(_ note: Notification) {
        queue.async { [self] in
            guard started else { return }
            if note.name == NSWorkspace.didActivateApplicationNotification,
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.activationPolicy == .regular, app.processIdentifier != ownPID
            {
                touchFocusedWindow(pid: app.processIdentifier)
            }
            schedule()
        }
    }

    fileprivate func handleAX(element: AXUIElement, notification: String) {
        queue.async { [self] in
            guard started else { return }
            if notification == kAXFocusedWindowChangedNotification || notification == kAXWindowCreatedNotification
                || notification == kAXMainWindowChangedNotification,
                let wid = Self.windowID(element)
            {
                var pid: pid_t = 0
                AXUIElementGetPid(element, &pid)
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    || notification == kAXWindowCreatedNotification
                {
                    mru.touch("\(pid):\(wid)", at: Date())
                }
            }
            schedule()
        }
    }

    private func touchFocusedWindow(pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &v) == .success,
            let v, CFGetTypeID(v) == AXUIElementGetTypeID()
        else { return }
        if let wid = Self.windowID(v as! AXUIElement) { mru.touch("\(pid):\(wid)", at: Date()) }
    }

    /// Throttle: one refresh at most every `debounce`, starting at the first event.
    private func schedule() {
        queue.async { [self] in
            guard started, pending == nil else { return }
            let work = DispatchWorkItem { [self] in
                pending = nil
                guard started else { return }
                refresh()
            }
            pending = work
            queue.asyncAfter(deadline: .now() + debounce, execute: work)
        }
    }

    // MARK: refresh (queue-confined)

    private struct AXWin {
        var pid: pid_t
        var wid: CGWindowID
        var title: String
        var minimized: Bool
        var element: AXUIElement
    }

    private func refresh() {
        let trusted = AXIsProcessTrusted()
        var diag = Diagnostics()
        func publish(_ items: [Item]) {
            flags.withLock { _needsAccessibility = !trusted; _diagnostics = diag }
            continuation.yield(items)
        }
        guard trusted else {
            publish([])
            return
        }

        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ownPID
        }
        var appByPID: [pid_t: NSRunningApplication] = [:]
        for a in apps { appByPID[a.processIdentifier] = a }
        syncObservers(pids: Set(appByPID.keys))

        let info = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
        let cands = WindowFilter.candidates(
            from: info, excludingPID: ownPID, allowedPIDs: Set(appByPID.keys))
        diag.cgCandidates = cands.count
        diag.cgOnScreen = cands.filter(\.isOnScreen).count
        var idsByPID: [pid_t: Set<CGWindowID>] = [:]
        var rank: [String: Int] = [:]
        for (i, c) in cands.enumerated() {
            idsByPID[c.pid, default: []].insert(c.windowID)
            rank["\(c.pid):\(c.windowID)"] = i
        }

        // AX is slow when an app hangs; query apps concurrently with a short timeout.
        let pids = Array(idsByPID.keys)
        let lock = NSLock()
        var found: [AXWin] = []
        DispatchQueue.concurrentPerform(iterations: pids.count) { i in
            let pid = pids[i]
            let wanted = idsByPID[pid] ?? []
            var local: [AXWin] = []
            for el in Self.axWindows(pid: pid) {
                guard let wid = Self.windowID(el), wanted.contains(wid) else { continue }
                local.append(
                    AXWin(pid: pid, wid: wid, title: Self.string(el, kAXTitleAttribute) ?? "",
                          minimized: Self.bool(el, kAXMinimizedAttribute) ?? false, element: el))
            }
            lock.withLock { found.append(contentsOf: local) }
        }
        diag.axWindows = found.count
        diag.minimized = found.filter(\.minimized).count
        found.sort { (rank["\($0.pid):\($0.wid)"] ?? .max) < (rank["\($1.pid):\($1.wid)"] ?? .max) }

        var items: [Item] = []
        var keys = Set<String>()
        for w in found {
            let key = "\(w.pid):\(w.wid)"
            registerWindow(w, key: key)
            guard !w.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let app = appByPID[w.pid]
            else { continue }
            keys.insert(key)
            mru.seedIfAbsent(key, at: startDate.addingTimeInterval(-Double(rank[key] ?? 0)))
            items.append(
                Item(
                    id: ItemID(source: .windows, key: key), kind: .window, title: w.title,
                    subtitle: app.localizedName,
                    keywords: app.bundleIdentifier.map { [$0] } ?? [],
                    lastUsed: mru.date(for: key), isOpen: true,
                    icon: app.bundleURL.map { .appURL($0) } ?? .none, bundleID: app.bundleIdentifier))
        }
        mru.retain(keys)
        registeredWindows = registeredWindows.filter { reg in found.contains { "\($0.pid):\($0.wid)" == reg } }
        diag.published = items.count
        publish(items)
    }

    // MARK: AX observers

    private func syncObservers(pids: Set<pid_t>) {
        for (pid, obs) in observers where !pids.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            observers[pid] = nil
        }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for pid in pids where observers[pid] == nil {
            var obs: AXObserver?
            guard AXObserverCreate(pid, axCallback, &obs) == .success, let obs else { continue }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            var ok = false
            for name in [
                kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                kAXWindowCreatedNotification, kAXWindowMiniaturizedNotification,
                kAXWindowDeminiaturizedNotification, kAXTitleChangedNotification,
            ] {
                let r = AXObserverAddNotification(obs, app, name as CFString, refcon)
                if r == .success { ok = true }
            }
            guard ok else { continue }  // app not ready yet; retried on the next refresh
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            observers[pid] = obs
        }
    }

    private func registerWindow(_ w: AXWin, key: String) {
        guard let obs = observers[w.pid], !registeredWindows.contains(key) else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXUIElementDestroyedNotification, kAXTitleChangedNotification] {
            _ = AXObserverAddNotification(obs, w.element, name as CFString, refcon)
        }
        registeredWindows.insert(key)
    }

    // MARK: AX helpers

    private static func axWindows(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success else { return [] }
        return (v as? [AXUIElement]) ?? []
    }

    private static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var id = CGWindowID(0)
        return _AXUIElementGetWindow(el, &id) == .success && id != 0 ? id : nil
    }

    private static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func bool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v,
            CFGetTypeID(v) == CFBooleanGetTypeID()
        else { return nil }
        return CFBooleanGetValue((v as! CFBoolean))
    }
}
