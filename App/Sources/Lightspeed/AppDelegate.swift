import AppKit
import LightspeedAppLogic
import LightspeedEngine
import QuartzCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var registry: SourceRegistry!
    private var model: LauncherViewModel!
    private var panel: PanelController!
    private var statusItem: StatusItemController!
    private var takeover: AppTakeover?
    private let permissionWindow = PermissionWindowController()
    private let chromeHelperWindow = ChromeHelperWindowController()
    private let tutorialWindow = TutorialWindowController()
    private lazy var settingsWindow = SettingsWindowController(
        onInstallChromeHelper: { [weak self] in self?.chromeHelperWindow.show() })
    private static let requestPermissionsNote = Notification.Name("com.useprimitive.app.requestPermissions")

    /// `--request-permissions`: open the one-shot permissions window at launch.
    private let requestPermissions = CommandLine.arguments.contains("--request-permissions")

    /// `--show-once`: show the panel a few times without taking keyboard focus, log show
    /// latency, then quit. Set PRIMITIVE_SNAPSHOT=/path.png to also dump the panel content.
    private let showOnce = CommandLine.arguments.contains("--show-once")
    /// `--self-test`: in-process end-to-end test (see SelfTest.swift); exits 0/1.
    private let selfTest = CommandLine.arguments.contains("--self-test")
    /// `primitive-ctl`'s socket; not started on debug runs.
    private var control: ControlServer?
    /// The ⌘Space registration, once one succeeds.
    private var commandSpaceID: UInt32?
    /// Set after the panel has been shown once on a first launch.
    private static let introducedKey = "firstRun.panelShown"
    private var isDebugRun: Bool { showOnce || selfTest }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !isDebugRun, let bid = Bundle.main.bundleIdentifier,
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

        // The built-in browser is experimental: release builds neither reopen nor save its pages.
        Browser.shared.persistsSession = !isDebugRun && BuildInfo.isDev
        if !isDebugRun { Updater.shared.start() }
        registry = SourceRegistry(sources: Composition.makeSources(demo: CommandLine.arguments.contains("--demo")))
        model = LauncherViewModel(registry: registry)
        // Debug runs and the self-test remember picks only in memory.
        model.picks = PickStore(file: isDebugRun ? nil : PickStore.defaultURL)
        panel = PanelController(model: model)
        panel.presentationSnapshot = { [weak registry] preset in
            preset == .claudeSwitch ? registry?.claudeSwitchSnapshot() : registry?.presentationSnapshot()
        }
        registry.onChange = { [weak model] in model?.catalogChanged() }
        panel.panel.onSettings = { [weak self] in
            self?.panel.hide()
            self?.settingsWindow.show()
        }
        registry.start()
        Browser.shared.onFocus = { [weak registry] id in registry?.bump(id) }
        Browser.shared.onSummon = { [weak self] what, page in self?.summon(from: page, what) }
        Browser.shared.restoreSession()

        statusItem = StatusItemController(
            onShow: { [weak self] in self?.summon(.global, start: CACurrentMediaTime()) },
            onSettings: { [weak self] in self?.settingsWindow.show() },
            onGrantPermissions: { [weak self] in self?.permissionWindow.show() },
            onInstallChromeHelper: { [weak self] in self?.chromeHelperWindow.show() })
        DistributedNotificationCenter.default().addObserver(
            forName: Self.requestPermissionsNote, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.permissionWindow.show() } }

        ChromeIntegration.installRegistrationIfNeeded()
        Permissions.logStatus()
        model.accessibilityNeeded = Permissions.accessibility != .granted
        model.claimCommandSpace = { [weak self] in self?.claimCommandSpace() ?? false }

        // A --show-once run must not compete with a normal running copy for the hotkeys.
        if !isDebugRun {
            registerGlobalHotkey()
            let takeover = AppTakeover { [weak self] request in
                let start = CACurrentMediaTime()
                switch request {
                case .chromeAddressBar: self?.summon(.chromeAddressBar(currentURL: nil), start: start)
                case .chromeNewTab: self?.summon(.chromeNewTab, start: start)
                case .chromeTabs: self?.summon(.global, preset: .tabs, start: start)
                case .claudeSwitch: self?.summon(.global, preset: .claudeSwitch, start: start)
                case .claudeNewSession: self?.summon(.global, preset: .claudeNewSession(folder: nil), start: start)
                case .global: self?.summon(.global, start: start)
                case .thisApp: self?.summon(.global, preset: .thisApp, start: start)
                }
            }
            takeover.start()
            self.takeover = takeover
            settingsWindow.model.takeover = takeover
            let commands = ControlCommands(
                findItem: { [weak self] id in self?.registry.items(of: .chrome).first { $0.id == id } },
                itemsOf: { [weak self] source in self?.registry.items(of: source) ?? [] },
                closeItem: { [weak self] item in try await self?.registry.close(item) },
                rankRows: { [weak self] text in
                    guard let self else { return [] }
                    let now = Date()
                    let q = Query(text: text, scope: .all, mode: .global, now: now, maxRows: Query.defaultMaxRows,
                                  appBundleID: nil, learned: self.model.picks.scores(for: text, now: now))
                    return search(q, in: self.registry.snapshot).rows.map(\.item).filter { $0.id.source != .web }
                })
            let control = ControlServer { args in await commands.run(args) }
            control.start()
            self.control = control
        }

        if showOnce { runShowOnce() }
        if selfTest { SelfTest(registry: registry, model: model, panel: panel).run() }
        if let i = CommandLine.arguments.firstIndex(of: "--real-dispatch-test"), i + 1 < CommandLine.arguments.count {
            SelfTest(registry: registry, model: model, panel: panel).runRealDispatch(instruction: CommandLine.arguments[i + 1])
        }
        permissionWindow.onClose = { [weak self] in self?.showTutorialOnce() }
        if requestPermissions { permissionWindow.show() }
        showSetupUntilFinished()
        offerChromeHelperOnce()
    }

    static let chromeHelperOfferedKey = "firstRun.chromeHelperOffered"
    private static let tutorialShownKey = "firstRun.tutorialShown"

    /// After the setup window closes the first time: the tour of the keys, ending in the panel.
    private func showTutorialOnce() {
        guard !isDebugRun, !UserDefaults.standard.bool(forKey: Self.tutorialShownKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.tutorialShownKey)
        let hasClaude = NSWorkspace.shared.urlForApplication(withBundleIdentifier: TakeoverApp.claude.bundleID) != nil
        tutorialWindow.show(hotkey: model.hotkeyFallback?.display ?? KeyCombo.commandSpace.display, hasClaude: hasClaude) {
            [weak self] in
            NSApp.activate()
            self?.summon(.global, start: CACurrentMediaTime())
        }
    }

    /// Offers the Chrome helper once, so nobody has to find it in the menu. Waits until
    /// Accessibility is on and nothing else is on screen, and asks only while Chrome is running:
    /// the helper only connects then, so a closed Chrome would look like a missing helper.
    /// Anyone who already has it connected is never asked.
    private func offerChromeHelperOnce() {
        guard !isDebugRun, !UserDefaults.standard.bool(forKey: Self.chromeHelperOfferedKey),
              ChromeIntegration.source != nil else { return }
        var chromeRunningSince: Date?
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let chrome = ChromeIntegration.source else { timer.invalidate(); return }
                if chrome.isConnected {
                    UserDefaults.standard.set(true, forKey: Self.chromeHelperOfferedKey)
                    timer.invalidate()
                    return
                }
                let chromeRunning = !NSRunningApplication.runningApplications(
                    withBundleIdentifier: ChromeIntegration.bundleID).isEmpty
                if !chromeRunning { chromeRunningSince = nil; return }
                let since = chromeRunningSince ?? Date()
                chromeRunningSince = since
                // Give an installed helper time to connect after Chrome starts.
                guard Date().timeIntervalSince(since) >= 10,
                      Permissions.accessibility == .granted,
                      !self.permissionWindow.isOpen, !self.tutorialWindow.isOpen, !self.panel.isVisible else { return }
                UserDefaults.standard.set(true, forKey: Self.chromeHelperOfferedKey)
                timer.invalidate()
                Log.notice("first run: offering the Chrome helper")
                self.chromeHelperWindow.show()
            }
        }
    }

    /// Opens the setup window (permissions and the Chrome helper) at every launch until the
    /// person closes it once. Closing it starts the tutorial, which ends by opening the panel.
    private func showSetupUntilFinished() {
        guard !isDebugRun, !requestPermissions, !PermissionWindowController.isFinished else { return }
        UserDefaults.standard.set(true, forKey: Self.introducedKey)
        Log.notice("launch: setup not finished, opening it")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.permissionWindow.show() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Browser.shared.prepareForTermination()
        model?.picks.saveNow()
        control?.stop()
        registry?.stop()
    }

    // MARK: hotkeys

    private func registerGlobalHotkey() {
        let spotlight = SpotlightShortcut.ownsCommandSpace()
        Log.notice("hotkey: Spotlight's ⌘Space shortcut is \(spotlight ? "ON" : "off or rebound")")
        // While Spotlight holds ⌘Space, taking it too opens both boxes at once (Carbon reports
        // success, and both fire). So use ⌥Space then, and claim ⌘Space once Spotlight lets go.
        if !spotlight {
            switch HotKeyCenter.shared.register(.commandSpace, action: { [weak self] in
                self?.summon(.global, start: CACurrentMediaTime())
            }) {
            case .success(let id):
                commandSpaceID = id
                Log.notice("hotkey: ⌘Space RegisterEventHotKey succeeded")
                return
            case .failure(let e):
                Log.notice("hotkey: ⌘Space RegisterEventHotKey failed: \(e)")
            }
        }
        switch HotKeyCenter.shared.register(.optionSpace, action: { [weak self] in
            self?.summon(.global, start: CACurrentMediaTime())
        }) {
        case .success:
            model.hotkeyFallback = .optionSpace
            Log.notice("hotkey: fallback ⌥Space registered")
        case .failure(let e):
            Log.error("hotkey: fallback ⌥Space failed too: \(e). Use the menu bar item.")
        }
        watchForCommandSpace()
    }

    /// Every 2 s until ⌘Space is ours: once Spotlight's shortcut is off, take ⌘Space and drop
    /// the ⌥Space notice, so it works the moment the switch flips in System Settings.
    private func watchForCommandSpace() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.commandSpaceID == nil else { timer.invalidate(); return }
                guard !SpotlightShortcut.ownsCommandSpace(), self.claimCommandSpace() else { return }
                self.model.hotkeyFallback = nil
                timer.invalidate()
            }
        }
    }

    /// Called on a show while the ⌥Space notice is up and Spotlight no longer has ⌘Space.
    /// Registers ⌘Space if the launch-time attempt failed. ⌥Space stays registered too.
    private func claimCommandSpace() -> Bool {
        if commandSpaceID != nil { return true }
        guard case .success(let id) = HotKeyCenter.shared.register(.commandSpace, action: { [weak self] in
            self?.summon(.global, start: CACurrentMediaTime())
        }) else { return false }
        commandSpaceID = id
        Log.notice("hotkey: ⌘Space registered after Spotlight let go of it")
        return true
    }

    /// Hotkey entry point. `start` is taken at handler entry for the latency measurement.
    private func summon(_ mode: SummonMode, preset: PanelPreset = .none, start: CFTimeInterval) {
        if panel.isVisible, preset.isClaude || model.preset.isClaude {
            // ⌘L / ⌘T in Claude again while open in that mode: just hide (no pass-through).
            if preset.isNewSession == model.preset.isNewSession, preset.isClaude, model.preset.isClaude {
                panel.hide()
                return
            }
            if !preset.isClaude, mode == .global {
                panel.hide()
                return
            }
        } else if panel.isVisible {
            // ⌘L again while open from ⌘L: hide, and Chrome's own address bar gets the ⌘L.
            if mode.isAddressBar, model.mode.isAddressBar {
                panel.hide()
                takeover?.passThroughCommandL()
                return
            }
            // Same hotkey again toggles off.
            if mode.sameKind(as: model.mode) || mode == .global {
                panel.hide()
                return
            }
        }
        if mode.isAddressBar, let chrome = ChromeIntegration.source {
            // ⌘L: start from the current tab's URL (pushed state with the extension; one
            // AppleScript call without it).
            Task { @MainActor in
                let tab = await chrome.currentTab()
                self.panel.show(mode: .chromeAddressBar(currentURL: tab?.url), prefill: tab?.url.absoluteString, start: start)
            }
            return
        }
        if case .claudeNewSession = preset {
            panel.show(mode: mode, preset: .claudeNewSession(folder: registry.newSessionFolder()), start: start)
            return
        }
        panel.show(mode: mode, preset: preset, start: start)
    }

    /// ⌘L / ⌘T in a Primitive page: the panel as that page's address bar, or for a new page.
    /// Esc gives focus back to the page.
    func summon(from page: PageWindowController, _ what: Browser.PageSummon) {
        let start = CACurrentMediaTime()
        let origin = PageOrigin.primitivePage(page.id)
        switch what {
        case .addressBar:
            let url = page.currentURL
            panel.show(mode: .chromeAddressBar(currentURL: url), prefill: url?.absoluteString, start: start,
                       origin: origin, returnFocusTo: page.window)
        case .newPage:
            panel.show(mode: .chromeNewTab, start: start, origin: origin, returnFocusTo: page.window)
        }
    }

    // MARK: debug

    /// Counts and timings only: no titles, paths or URLs.
    private func reportCounts() {
        var lines: [String] = []
        for (id, n) in registry.itemCounts() { lines.append("source \(id.rawValue): \(n.map(String.init) ?? "never published") items") }
        let snap = registry.snapshot
        lines.append("snapshot: \(snap.items.count) items, \(snap.mru.count) MRU ids, last build \(String(format: "%.2f", registry.lastBuildMillis)) ms off-main (\(registry.buildCount) builds)")
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = Snapshot(items: snap.items, mru: snap.mru)
        lines.append(String(format: "snapshot rebuild on demand: %.2f ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        let now = Date()
        for text in ["", "l", "light", "chrome", "term", "waiting", "github.com"] {
            var times: [Double] = []
            var result = Results(rows: [], counts: [:], selectedIndex: 0)
            for _ in 0..<50 {
                let a = CFAbsoluteTimeGetCurrent()
                result = search(Query(text: text, scope: .all, mode: .global, now: now), in: snap)
                times.append((CFAbsoluteTimeGetCurrent() - a) * 1000)
            }
            times.sort()
            let counts = Scope.allCases.filter { $0 != .all }.map { "\($0.title.lowercased())=\(result.counts[$0] ?? 0)" }.joined(separator: " ")
            lines.append(String(format: "search %-12@ median %.3f ms, max %.3f ms, %d rows (%@)",
                                "\"\(text)\"" as NSString, times[times.count / 2], times.last!, result.rows.count, counts as NSString))
        }
        let deduped = RecentsDedupe.apply(search(Query(text: "", now: now), in: snap), hasTabs: registry.hasTabs, hasSessions: registry.hasSessions)
        lines.append("recents after de-dup: \(deduped.rows.count) rows, selected index \(deduped.selectedIndex)")
        lines.append("windows source needs accessibility: \(Composition.windowsSource?.needsAccessibility ?? false)")
        for l in lines {
            print("[show-once] " + l)
            Log.notice("show-once: " + l)
        }
    }

    /// Chrome counts only: no titles, URLs or profile names.
    private func reportChrome() async {
        guard let chrome = ChromeIntegration.source else { return }
        let d = await chrome.diagnostics()
        let profiles = chrome.connectedProfiles
        var lines = [
            "chrome: \(profiles.isEmpty ? "tabs from AppleScript (no extension connected)" : "tabs from the extension"), connected profiles=\(profiles.count), registration present=\(ChromeIntegration.registrationInstalled)",
            "chrome: totals tabs=\(d.tabs) appleScriptTabs=\(d.appleScriptTabs) history=\(d.history) bookmarks=\(d.bookmarks)"
                + (d.lastAppleScriptMillis.map { String(format: ", AppleScript read %.0f ms", $0) } ?? "")
                + (d.appleScriptError != nil ? ", AppleScript error" : "") + (d.listenError != nil ? ", socket listen error" : ""),
        ]
        for (i, p) in profiles.enumerated() {
            lines.append("chrome: profile \(i + 1): tabs=\(p.tabCount) history=\(p.historyCount) bookmarks=\(p.bookmarkCount)")
        }
        let items = registry.items(of: .chrome)
        let snap = registry.snapshot
        let recents = RecentsDedupe.apply(search(Query(text: "", now: Date()), in: snap), hasTabs: registry.hasTabs, hasSessions: registry.hasSessions)
        let chromeWindowRows = recents.rows.filter { $0.item.kind == .window && $0.item.bundleID == ChromeIntegration.bundleID }.count
        let chromeWindows = registry.items(of: .windows).filter { $0.bundleID == ChromeIntegration.bundleID }.count
        lines.append("chrome: items tab=\(items.filter { $0.kind == .tab }.count) history=\(items.filter { $0.kind == .history }.count) bookmark=\(items.filter { $0.kind == .bookmark }.count); Chrome windows=\(chromeWindows), Chrome window rows in recents=\(chromeWindowRows) (hasTabs=\(registry.hasTabs))")
        for l in lines {
            print("[show-once] " + l)
            Log.notice("show-once: " + l)
        }
    }

    private func runShowOnce() {
        Task { @MainActor in
            // Let every source publish once (cold Claude load, app scan), then let the
            // off-main Snapshot build land.
            let deadline = Date().addingTimeInterval(8)
            while !registry.allSourcesPublished, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            // Chrome without the extension: one AppleScript read, as a show would trigger.
            if let chrome = ChromeIntegration.source, !chrome.isConnected { await chrome.refreshNow() }
            try? await Task.sleep(for: .milliseconds(400))
            reportCounts()
            await reportChrome()
            for i in 0..<4 {
                panel.show(mode: .global, start: CACurrentMediaTime(), takeKey: false)
                let snapshot = i == 0 ? ProcessInfo.processInfo.environment["PRIMITIVE_SNAPSHOT"] : nil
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
                let line = String(format: "show latency: first %.1f ms, warm avg %.1f ms over %d (%@)", l[0], warmAvg, warm.count,
                                  l.map { String(format: "%.1f", $0) }.joined(separator: ", "))
                print("[show-once] " + line)
                Log.notice("show-once: " + line)
            }
            if let chrome = ChromeIntegration.source {
                let d = await chrome.diagnostics()
                let withIcon = registry.items(of: .chrome).filter { chrome.faviconURL(for: $0) != nil }.count
                // Do the extension's tab ids equal AppleScript's `id of tab`? Counts only.
                let extIDs = Set(registry.items(of: .chrome).filter { $0.kind == .tab }.compactMap { ChromeTabKey.parse($0.id.key).tabID })
                var asIDs = Set<Int>()
                if let out = NSAppleScript(source: "tell application \"Google Chrome\" to get id of every tab of every window")?.executeAndReturnError(nil) {
                    func walk(_ d: NSAppleEventDescriptor) {
                        if d.numberOfItems > 0 { for i in 1...d.numberOfItems { if let c = d.atIndex(i) { walk(c) } } }
                        else if let n = Int(d.stringValue ?? "") { asIDs.insert(n) }
                    }
                    walk(out)
                }
                let idLine = "chrome: tab ids extension=\(extIDs.count) appleScript=\(asIDs.count) matching=\(extIDs.intersection(asIDs).count)"
                print("[show-once] " + idLine)
                Log.notice("show-once: " + idLine)
                let line = "chrome: extension path connected profiles=\(chrome.connectedProfiles.count) tabs via extension=\(d.tabs) history=\(d.history) bookmarks=\(d.bookmarks) rows with a favicon URL=\(withIcon) favicons resolved=\(FaviconLoader.shared.resolvedCount)"
                print("[show-once] " + line)
                Log.notice("show-once: " + line)
            }
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }
}
