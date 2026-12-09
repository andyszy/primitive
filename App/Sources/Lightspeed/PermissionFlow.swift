import AppKit
import ApplicationServices
import CoreGraphics
import Observation
import SwiftUI

// The setup window. Opens on first launch, from `--request-permissions`, and from the menu bar
// item "Set Up Primitive…". Goes through the permissions and the Chrome helper one step at a
// time, in order, and moves on when a step's status flips. Polls every 0.5 s. Logs status
// transitions (status only) to the unified log.

enum PermissionStatus: String, Sendable {
    case granted = "Granted"
    case denied = "Not granted"
    case notDetermined = "Not asked yet"
    case appNotRunning = "Unknown (app not running)"
    case notInstalled = "App not installed"
    case relaunchNeeded = "Relaunch needed"
    case checking = "Waiting for your answer…"

    var isDone: Bool { self == .granted || self == .notInstalled }
}

enum PermissionKind: Int, CaseIterable, Sendable {
    case accessibility
    /// Not a permission: Spotlight's own ⌘Space shortcut turned off, so ⌘Space opens Primitive.
    case spotlightShortcut
    case automationChrome
    /// Not a permission: the Chrome helper extension, done once it connects.
    case chromeHelper
    case automationSystemEvents
    case appDataClaude
    case screenRecording

    var title: String {
        switch self {
        case .accessibility: "Device Control and Data Access"
        case .spotlightShortcut: "Give ⌘Space to Primitive"
        case .automationChrome: "Automation → Google Chrome"
        case .automationSystemEvents: "Automation → System Events"
        case .chromeHelper: "Add the Chrome helper"
        case .appDataClaude: "Data from other apps → Claude"
        case .screenRecording: "Screen Recording"
        }
    }

    var why: String {
        switch self {
        case .accessibility: "See and switch windows in other apps."
        case .spotlightShortcut: "Under Spotlight, turn off Show Spotlight search."
        case .automationChrome: "List and switch Chrome tabs."
        case .automationSystemEvents: "Read window and process details."
        case .chromeHelper: "Tabs, history and bookmarks from every Chrome profile."
        case .appDataClaude: "Read Claude's session list."
        case .screenRecording: "Window titles on other Spaces."
        }
    }

    /// Privacy & Security panes. Opened only when the user clicks "Open Settings".
    var settingsURL: URL {
        // This OS has no pane anchor for "data from other apps" (no Privacy_AppData in the
        // Privacy & Security extension), so that row opens the Privacy & Security root.
        if self == .spotlightShortcut { return SpotlightShortcut.settingsURL }
        if self == .appDataClaude {
            return URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!
        }
        let anchor =
            switch self {
            case .accessibility: "Privacy_Accessibility"
            case .automationChrome, .automationSystemEvents: "Privacy_Automation"
            case .appDataClaude, .chromeHelper, .spotlightShortcut: ""
            case .screenRecording: "Privacy_ScreenCapture"
            }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }

    /// Whether a "no" answer to the prompt also counts as an answer we can move past.
    /// Accessibility, Screen Recording and Input Monitoring send the user to Settings instead
    /// of asking yes/no, so those only move on when granted (or via Skip).
    var advancesOnDenied: Bool {
        switch self {
        case .automationChrome, .automationSystemEvents, .appDataClaude: true
        default: false
        }
    }

    fileprivate var targetBundleID: String? {
        switch self {
        case .automationChrome: "com.google.Chrome"
        case .automationSystemEvents: "com.apple.systemevents"
        default: nil
        }
    }

    fileprivate var dataPath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch self {
        case .appDataClaude: return home + "/Library/Application Support/Claude"
        default: return nil
        }
    }
}

/// Status probes. None of `status(...)` prompts; only `request(...)` does.
enum PermissionProbe {
    /// The steps asked once already, by case name (the case order changed in 0.1.3).
    private static let attemptedKey = "permissions.appDataAttemptedNames"

    static func status(_ kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .automationChrome, .automationSystemEvents:
            let bid = kind.targetBundleID!
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) != nil else { return .notInstalled }
            guard let desc = NSAppleEventDescriptor(bundleIdentifier: bid).aeDesc else { return .appNotRunning }
            switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false) {
            case noErr: return .granted
            case OSStatus(errAEEventNotPermitted): return .denied
            case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
            default: return .appNotRunning
            }
        case .appDataClaude:
            // Touching the data is what triggers the prompt, so only re-probe after the user
            // has asked once.
            guard attempted(kind) else { return .notDetermined }
            return readData(kind)
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .spotlightShortcut:
            return SpotlightShortcut.ownsCommandSpace() ? .notDetermined : .granted
        case .chromeHelper:
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil else {
                return .notInstalled
            }
            return (Composition.chromeSource?.isConnected ?? false) ? .granted : .notDetermined
        }
    }

    /// Triggers the system prompt. Blocking (Apple Events and file reads wait for the user's
    /// answer), so it runs on the flow's background queue.
    static func request(_ kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return status(kind)
        case .automationChrome, .automationSystemEvents:
            let bid = kind.targetBundleID!
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) != nil else { return .notInstalled }
            let source =
                kind == .automationChrome
                ? "tell application id \"com.google.Chrome\" to count windows"
                : "tell application id \"com.apple.systemevents\" to count processes"
            var error: NSDictionary?
            _ = NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let code = error?[NSAppleScript.errorNumber] as? Int, code == -1743 { return .denied }
            let s = status(kind)
            return s == .appNotRunning ? (error == nil ? .granted : .denied) : s
        case .appDataClaude:
            var set = Set(UserDefaults.standard.stringArray(forKey: attemptedKey) ?? [])
            set.insert("\(kind)")
            UserDefaults.standard.set(Array(set), forKey: attemptedKey)
            return readData(kind)
        case .screenRecording:
            if CGRequestScreenCaptureAccess() { return .granted }
            // The grant usually only takes effect after a relaunch.
            return .relaunchNeeded
        case .chromeHelper, .spotlightShortcut:
            // Handled on the main actor by PermissionFlow.request (it opens a web page).
            return status(kind)
        }
    }

    private static func attempted(_ kind: PermissionKind) -> Bool {
        (UserDefaults.standard.stringArray(forKey: attemptedKey) ?? []).contains("\(kind)")
    }

    /// Lists Claude's folder.
    private static func readData(_ kind: PermissionKind) -> PermissionStatus {
        guard let path = kind.dataPath else { return .notDetermined }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return .notInstalled }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: path)
            return .granted
        } catch {
            return .denied
        }
    }
}

@MainActor
@Observable
final class PermissionFlow {
    private(set) var statuses: [PermissionKind: PermissionStatus] = [:]
    /// The step being asked right now; nil when finished.
    private(set) var current: PermissionKind? = PermissionKind.allCases.first
    private(set) var inFlight: PermissionKind?
    private(set) var requested: Set<PermissionKind> = []
    private var skipped: Set<PermissionKind> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let queue = DispatchQueue(label: "com.useprimitive.permissions")
    @ObservationIgnored private var polling = false

    var allSet: Bool { current == nil }

    func start() {
        Log.notice("permissions flow: opened")
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        Log.notice("permissions flow: closed")
    }

    func status(_ k: PermissionKind) -> PermissionStatus {
        if inFlight == k { return .checking }
        return statuses[k] ?? .notDetermined
    }

    /// Ask for `kind` now (the row's button, or the automatic step).
    func request(_ kind: PermissionKind) {
        guard inFlight == nil else { return }
        if kind == .spotlightShortcut {
            requested.insert(kind)
            Log.notice("permissions flow: opening Keyboard Shortcuts")
            NSWorkspace.shared.open(SpotlightShortcut.settingsURL)
            return
        }
        if kind == .chromeHelper {
            // Opens the store page; the step finishes when the helper connects.
            requested.insert(kind)
            Log.notice("permissions flow: opening the Chrome helper's store page")
            ChromeIntegration.openStoreListing()
            return
        }
        inFlight = kind
        requested.insert(kind)
        Log.notice("permissions flow: requesting \(kind.title)")
        queue.async {
            let result = PermissionProbe.request(kind)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.inFlight = nil
                    self.apply(kind, result)
                    self.advance()
                }
            }
        }
    }

    func skip() {
        guard let c = current else { return }
        skipped.insert(c)
        Log.notice("permissions flow: skipped \(c.title)")
        advance()
    }

    func relaunch() {
        Log.notice("permissions flow: relaunching")
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\" --args --request-permissions", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: private

    private func poll() {
        guard !polling else { return }
        polling = true
        let skip = inFlight
        queue.async {
            var fresh: [PermissionKind: PermissionStatus] = [:]
            for k in PermissionKind.allCases where k != skip { fresh[k] = PermissionProbe.status(k) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.polling = false
                    for (k, s) in fresh {
                        // Keep "relaunch needed" until the grant actually shows up.
                        if self.statuses[k] == .relaunchNeeded, s != .granted { continue }
                        self.apply(k, s)
                    }
                    self.advance()
                }
            }
        }
    }

    private func apply(_ kind: PermissionKind, _ new: PermissionStatus) {
        let old = statuses[kind]
        guard old != new else { return }
        statuses[kind] = new
        Log.notice("permissions: \(kind.title): \(old?.rawValue ?? "—") -> \(new.rawValue)")
    }

    /// Moves past every step that is done (or answered, for yes/no prompts, or skipped),
    /// then asks for the next one.
    private func advance() {
        guard inFlight == nil else { return }
        while let c = current {
            let s = statuses[c] ?? .notDetermined
            let answered = requested.contains(c) && c.advancesOnDenied && s == .denied
            if s.isDone || answered || skipped.contains(c) {
                // The setup asked about the helper, so the separate one-time offer isn't needed.
                if c == .chromeHelper { UserDefaults.standard.set(true, forKey: AppDelegate.chromeHelperOfferedKey) }
                current = PermissionKind(rawValue: c.rawValue + 1)
            } else {
                break
            }
        }
        if let c = current {
            // The helper step waits for a click: opening Chrome by itself would be a surprise.
            if !requested.contains(c), statuses[c] != nil, c != .chromeHelper, c != .spotlightShortcut { request(c) }
        } else if !loggedDone {
            loggedDone = true
            Log.notice("permissions flow: all set")
        }
    }
    @ObservationIgnored private var loggedDone = false
}

struct PermissionFlowView: View {
    let flow: PermissionFlow
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(flow.allSet ? "You're set up" : "Set up Primitive").font(.title2.weight(.semibold))
                    Text(flow.allSet
                         ? "Next, a quick tour of the keys."
                         : "Answer each macOS prompt as it appears, and Primitive moves to the next step by itself.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(PermissionKind.allCases, id: \.self) { kind in
                    row(kind)
                    if kind != PermissionKind.allCases.last { Divider() }
                }
            }
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                if !flow.allSet {
                    Button("Skip This Step", action: flow.skip).disabled(flow.inFlight != nil)
                }
                Spacer()
                Button(flow.allSet ? "Continue" : "Close", action: close)
                    .keyboardShortcut(flow.allSet ? .defaultAction : .cancelAction)
            }
        }
        .padding(20)
        .frame(width: 600)
    }

    private func row(_ kind: PermissionKind) -> some View {
        let s = flow.status(kind)
        let isCurrent = flow.current == kind
        return HStack(spacing: 10) {
            Circle().fill(color(s)).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(kind.rawValue + 1). \(kind.title)").fontWeight(isCurrent ? .semibold : .regular)
                Text("\(label(kind, s)) · \(kind.why)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if kind == .spotlightShortcut {
                if !s.isDone {
                    Button("Open Keyboard Shortcuts") { flow.request(.spotlightShortcut) }
                        .buttonStyle(.borderedProminent)
                        .tint(isCurrent ? Color.primitiveOrange : .gray)
                }
            } else if kind == .chromeHelper {
                if !s.isDone {
                    Button("Open Chrome Web Store") { flow.request(.chromeHelper) }
                        .buttonStyle(.borderedProminent)
                        .tint(isCurrent ? Color.primitiveOrange : .gray)
                }
            } else {
                if s == .relaunchNeeded {
                    Button("Relaunch", action: flow.relaunch)
                } else if !s.isDone {
                    Button("Request") { flow.request(kind) }.disabled(flow.inFlight != nil)
                }
                // "Data from other apps" has no switch in System Settings, so no button for it.
                if !s.isDone, kind != .appDataClaude {
                    Button("Open Settings") { NSWorkspace.shared.open(kind.settingsURL) }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(isCurrent ? Color.primitiveOrange.opacity(0.08) : .clear)
    }

    private func label(_ kind: PermissionKind, _ s: PermissionStatus) -> String {
        if kind == .spotlightShortcut { return s == .granted ? "Primitive has ⌘Space" : "Spotlight has ⌘Space" }
        guard kind == .chromeHelper else { return s.rawValue }
        switch s {
        case .granted: return "Connected"
        case .notInstalled: return "Chrome not installed"
        default:
            return flow.requested.contains(.chromeHelper)
                ? "Click Add to Chrome on the store page" : "Not added yet"
        }
    }

    private func color(_ s: PermissionStatus) -> Color {
        switch s {
        case .granted: .green
        case .notInstalled: .gray
        case .denied: .red
        case .relaunchNeeded, .checking: .orange
        case .notDetermined, .appNotRunning: .yellow
        }
    }
}

extension Color {
    /// The site's international orange, the icon's color.
    static let primitiveOrange = Color(red: 0xF0 / 255, green: 0x4A / 255, blue: 0)
}

/// A normal titled window. The app turns `.regular` while it is open so it can be front and
/// receive the prompts' focus, then returns to `.accessory`.
@MainActor
final class PermissionWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var flow: PermissionFlow?
    /// Runs after the person closes the window (Continue, Close or the close button).
    var onClose: (() -> Void)?

    /// Set once the person closes the setup window themselves. Until then it reopens at every
    /// launch, so a "Quit & Reopen" from System Settings (or our own Relaunch) brings it back.
    static let finishedKey = "setup.finished"
    static var isFinished: Bool { UserDefaults.standard.bool(forKey: finishedKey) }
    private var terminating = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.terminating = true } }
    }

    var isOpen: Bool { window != nil }

    func show() {
        NSApp.setActivationPolicy(.regular)
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let flow = PermissionFlow()
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 480),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Set Up Primitive"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: PermissionFlowView(flow: flow, close: { [weak w] in w?.close() }))
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        window = w
        self.flow = flow
        flow.start()
    }

    func windowWillClose(_ notification: Notification) {
        flow?.stop()
        flow = nil
        window = nil
        // Quitting isn't finishing: the window comes back at the next launch.
        guard !terminating else { return }
        UserDefaults.standard.set(true, forKey: Self.finishedKey)
        Log.notice("setup: finished")
        NSApp.setActivationPolicy(.accessory)
        if let onClose { DispatchQueue.main.async(execute: onClose) }
    }
}
