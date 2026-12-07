import AppKit
import QuartzCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var registry: SourceRegistry!
    private var model: LauncherViewModel!
    private var panel: PanelController!
    private var statusItem: StatusItemController!
    private var chromeTakeover: ChromeTakeover!
    private let permissionWindow = PermissionWindowController()
    private static let requestPermissionsNote = Notification.Name("dev.lightspeed.app.requestPermissions")

    /// `--request-permissions`: open the one-shot permissions window at launch.
    private let requestPermissions = CommandLine.arguments.contains("--request-permissions")

    /// `--show-once`: show the panel a few times without taking keyboard focus, log show
    /// latency, then quit. Set LIGHTSPEED_SNAPSHOT=/path.png to also dump the panel content.
    private let showOnce = CommandLine.arguments.contains("--show-once")

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !showOnce, let bid = Bundle.main.bundleIdentifier,
            NSRunningApplication.runningApplications(withBundleIdentifier: bid).count > 1
        {
            if requestPermissions {
                // Ask the running copy to open its permissions window instead.
                DistributedNotificationCenter.default().postNotificationName(
                    Self.requestPermissionsNote, object: nil, userInfo: nil, deliverImmediately: true)
            }
            Log.notice("another instance is running; exiting")
            NSApp.terminate(nil)
            return
        }
        Log.notice("launch pid=\(ProcessInfo.processInfo.processIdentifier) bundle=\(Bundle.main.bundlePath)")

        registry = SourceRegistry(sources: Composition.makeSources())
        model = LauncherViewModel(engine: Composition.makeEngine(), registry: registry)
        panel = PanelController(model: model)
        registry.onChange = { [weak model] in model?.catalogChanged() }
        registry.start()

        statusItem = StatusItemController(
            onShow: { [weak self] in self?.summon(.global, start: CACurrentMediaTime()) },
            onGrantPermissions: { [weak self] in self?.permissionWindow.show() })
        DistributedNotificationCenter.default().addObserver(
            forName: Self.requestPermissionsNote, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.permissionWindow.show() } }

        Permissions.logStatus()
        model.accessibilityNeeded = Permissions.accessibility != .granted

        registerGlobalHotkey()
        chromeTakeover = ChromeTakeover { [weak self] mode in self?.summon(mode, start: CACurrentMediaTime()) }
        chromeTakeover.start()

        if showOnce { runShowOnce() }
        if requestPermissions { permissionWindow.show() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        registry?.stop()
    }

    // MARK: hotkeys

    private func registerGlobalHotkey() {
        let spotlight = SpotlightShortcut.ownsCommandSpace()
        let primary = HotKeyCenter.shared.register(.commandSpace) { [weak self] in
            self?.summon(.global, start: CACurrentMediaTime())
        }
        switch primary {
        case .success: Log.notice("hotkey: ⌘Space RegisterEventHotKey succeeded")
        case .failure(let e): Log.notice("hotkey: ⌘Space RegisterEventHotKey failed: \(e)")
        }
        Log.notice("hotkey: Spotlight's ⌘Space shortcut is \(spotlight ? "ON (it will take ⌘Space first)" : "off or rebound")")

        // Carbon usually reports success even while Spotlight's symbolic hotkey holds ⌘Space,
        // and Spotlight wins. So fall back whenever either signal says ⌘Space isn't ours.
        guard spotlight || (try? primary.get()) == nil else { return }
        switch HotKeyCenter.shared.register(.optionSpace, action: { [weak self] in
            self?.summon(.global, start: CACurrentMediaTime())
        }) {
        case .success:
            model.hotkeyFallback = .optionSpace
            Log.notice("hotkey: fallback ⌥Space registered")
        case .failure(let e):
            Log.error("hotkey: fallback ⌥Space failed too: \(e). Use the menu bar item.")
        }
    }

    /// Hotkey entry point. `start` is taken at handler entry for the latency measurement.
    private func summon(_ mode: SummonMode, start: CFTimeInterval) {
        if panel.isVisible {
            // Same hotkey again toggles off. ⌘L twice should pass through to Chrome's own
            // address bar; for now it just closes Lightspeed (see open issues).
            if mode == model.mode || mode == .global {
                panel.hide()
                return
            }
        }
        panel.show(mode: mode, start: start)
    }

    // MARK: debug

    private func runShowOnce() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))  // let sources publish
            for i in 0..<4 {
                panel.show(mode: .global, start: CACurrentMediaTime(), takeKey: false)
                let snapshot = i == 0 ? ProcessInfo.processInfo.environment["LIGHTSPEED_SNAPSHOT"] : nil
                if snapshot != nil { Log.notice("show-once: panel window id \(panel.panel.windowNumber)") }
                // With a snapshot requested, the first show stays up longer so an external
                // `screencapture -l <id>` can grab the real glass.
                try? await Task.sleep(for: .milliseconds(snapshot == nil ? 450 : 1500))
                if let snapshot { panel.writeSnapshot(to: URL(fileURLWithPath: snapshot)) }
                panel.hide()
                try? await Task.sleep(for: .milliseconds(150))
            }
            let l = panel.latencies
            if !l.isEmpty {
                let warm = l.dropFirst()
                let warmAvg = warm.isEmpty ? 0 : warm.reduce(0, +) / Double(warm.count)
                Log.notice(String(format: "show-once: first %.1f ms, warm avg %.1f ms over %d (%@)", l[0], warmAvg, warm.count,
                                  l.map { String(format: "%.1f", $0) }.joined(separator: ", ")))
            }
            NSApp.terminate(nil)
        }
    }
}
