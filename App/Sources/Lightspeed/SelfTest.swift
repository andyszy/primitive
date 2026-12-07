import AppKit
import ApplicationServices
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import ScreenCaptureKit
import UniformTypeIdentifiers

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// `--self-test`: an end-to-end run inside the app. No keystrokes are posted to the system:
/// text goes in through the search field's field editor (the same path typing uses) and keys go
/// through `LauncherPanel.sendEvent` (the same handler real key events reach). Prints one
/// PASS/FAIL line per step with timings and counts only, then exits 0 or 1.
@MainActor
final class SelfTest {
    private let registry: SourceRegistry
    private let model: LauncherViewModel
    private let panel: PanelController
    private var failures = 0
    private var passes = 0
    private let started = CACurrentMediaTime()

    init(registry: SourceRegistry, model: LauncherViewModel, panel: PanelController) {
        self.registry = registry
        self.model = model
        self.panel = panel
    }

    func run() {
        Task { @MainActor in
            await body()
            await claudeModeSteps()
            await chromeSteps()
            let line = "\(failures == 0 ? "PASS" : "FAIL") self-test: \(passes) passed, \(failures) failed, \(ms(since: started)) total"
            report(line)
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    // MARK: steps

    private func body() async {
        // Sources first.
        _ = await waitUntil(8) { self.registry.allSourcesPublished }
        try? await Task.sleep(for: .milliseconds(500))
        let counts = registry.itemCounts().map { "\($0.0.rawValue)=\($0.1 ?? -1)" }.joined(separator: " ")
        report("INFO sources: \(counts)")

        // Start like a real summon: Lightspeed is NOT the active app.
        if NSApp.isActive {
            NSApp.deactivate()
            _ = await waitUntil(1) { !NSApp.isActive }
        }
        guard let orig = NSWorkspace.shared.frontmostApplication, orig != .current else {
            fail("setup", 0, "no other frontmost app")
            return
        }
        let origPID = orig.processIdentifier
        let origFocused = focusedWindowID(pid: origPID)
        report("INFO setup: lightspeed active=\(NSApp.isActive), original app isFinder=\(orig.bundleIdentifier == "com.apple.finder") has focused window=\(origFocused != nil)")

        // 1. Show, keyed, field focused, sized before ordering front.
        var t = CACurrentMediaTime()
        panel.show(mode: .global, start: t, takeKey: true)
        let firstFrameHeight = panel.panel.frame.height
        let keyed = await waitUntil(1) { self.panel.panel.isKeyWindow && self.fieldIsFirstResponder }
        check("show keyed + field focused", t, keyed && firstFrameHeight == model.panelHeight.rounded() && onScreen,
              "rows=\(model.rows.count) more=\(model.moreCount) height=\(Int(firstFrameHeight)) max=\(Int(model.maxPanelHeight))")

        // 2. Flip to previous: first row is where we are, the selection is the one before.
        let current = registry.currentItemID()
        let rowIDs = model.rows.map(\.item.id)
        let currentShown = current.map { rowIDs.first == $0 } ?? false
        let currentHidden = current.map { !rowIDs.contains($0) } ?? true  // e.g. Claude window de-duplicated
        let sel = model.selectedRow?.item
        check("flip-to-previous presentation", CACurrentMediaTime(),
              current != nil && sel != nil && sel?.id != current && (currentShown ? model.selectedIndex == 1 : currentHidden),
              "current=\(current?.source.rawValue ?? "nil") shownFirst=\(currentShown) selectedIndex=\(model.selectedIndex) selectedKind=\(sel?.kind.rawValue ?? "nil")")

        // 2b. The field never moves while the result count changes, and the window is exactly
        // as tall as its content (footer last, ~8 pt under it).
        await fieldStability()

        // 3. Typing through the field editor.
        t = CACurrentMediaTime()
        type("finder")
        let finderRow = model.rows.firstIndex { $0.item.kind == .app && $0.item.bundleID == "com.apple.finder" }
        check("type via field editor", t,
              model.query == "finder" && LauncherTextField.current?.stringValue == "finder" && finderRow != nil && (model.counts[.apps] ?? 0) >= 1,
              "rows=\(model.rows.count) apps=\(model.counts[.apps] ?? 0) windows=\(model.counts[.windows] ?? 0)")

        // 4. Arrow keys and ⌃N/⌃P through the panel's key handler.
        t = CACurrentMediaTime()
        let s0 = model.selectedIndex
        key(125, "\u{F701}")
        let afterDown = model.selectedIndex
        key(126, "\u{F700}")
        let afterUp = model.selectedIndex
        key(45, "\u{0E}", .control)
        let afterCtrlN = model.selectedIndex
        key(35, "\u{10}", .control)
        let n = model.rows.count
        check("arrows + ctrl-N/P", t,
              n > 1 && afterDown == (s0 + 1) % n && afterUp == s0 && afterCtrlN == (s0 + 1) % n && model.selectedIndex == s0,
              "rows=\(n) path=\(s0)->\(afterDown)->\(afterUp)->\(afterCtrlN)->\(model.selectedIndex)")

        // 5. Scope keys and the detail line.
        t = CACurrentMediaTime()
        await ensureShown("⌘3 step")
        type("")
        key(20, "3", .command)  // ⌘3 = Claude
        let claudeCount = model.counts[.claude] ?? 0
        if claudeCount > 0, let row = model.selectedRow {
            let detail = LauncherViewModel.showsDetail(row.item, selected: true)
            try? await Task.sleep(for: .milliseconds(30))
            check("⌘3 scope + detail line", t,
                  model.scope == .claude && row.item.kind == .session && detail && panel.panel.frame.height == model.panelHeight.rounded(),
                  "claude=\(claudeCount) rows=\(model.rows.count) more=\(model.moreCount) detail=\(detail)")
        } else {
            check("⌘3 scope + detail line", t, model.scope == .claude, "no Claude sessions; scope only")
        }
        key(48, "\t")  // ⇥ moves on from Claude
        let afterTab = model.scope
        key(18, "1", .command)
        check("⇥ and ⌘1", CACurrentMediaTime(), afterTab != .claude && model.scope == .all, "")

        // 6. Activation: ↵ on the Finder app row must bring Finder forward and hide the panel.
        type("finder")
        guard let fi = model.rows.firstIndex(where: { $0.item.kind == .app && $0.item.bundleID == "com.apple.finder" }) else {
            fail("activate Finder", 0, "no Finder row")
            panel.hide()
            return
        }
        selectIndex(fi)
        t = CACurrentMediaTime()
        key(36, "\r")
        let finderFront = await waitUntil(1) {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" && !self.panel.isVisible
        }
        check("↵ activates Finder", t, finderFront,
              "frontmostIsFinder=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder") panelHidden=\(!panel.isVisible) lightspeedActive=\(NSApp.isActive)")

        // 7. ⌘Space, ↵ flips back to the original app (and restores the user's state).
        try? await Task.sleep(for: .milliseconds(350))  // let WindowsSource stamp the focus change
        t = CACurrentMediaTime()
        panel.show(mode: .global, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        let selApp = model.selectedRow.flatMap { appPID(of: $0.item) }
        let queryWasEmpty = model.query.isEmpty && LauncherTextField.current?.stringValue == ""
        let describe: (Item) -> String = { i in
            let pid = self.appPID(of: i)
            let who = pid == origPID ? "orig" : NSRunningApplication(processIdentifier: pid ?? -1)?.bundleIdentifier?.split(separator: ".").last.map(String.init) ?? "?"
            return "\(i.kind.rawValue)/\(who)"
        }
        let top3 = model.rows.prefix(4).map { describe($0.item) + String(format: "@%.1fs", -($0.item.lastUsed ?? .distantPast).timeIntervalSinceNow) }
        let all = registry.snapshot.items
        let mru5 = registry.snapshot.mru.prefix(5).map { id in all.first { $0.id == id }.map(describe) ?? "?" }
        report("INFO flip: orig=\(orig.bundleIdentifier?.split(separator: ".").last ?? "?") mru=\(mru5) presentation=\(model.presentationSnapshot != nil)")
        let curDesc = registry.currentItemID().flatMap { id in self.registry.items(of: id.source).first { $0.id == id } }.map(describe) ?? "nil"
        key(36, "\r")
        let back = await waitUntil(1) { NSWorkspace.shared.frontmostApplication?.processIdentifier == origPID && !self.panel.isVisible }
        check("flip back with ↵ (restores original app)", t, back && selApp == origPID && queryWasEmpty,
              "queryEmpty=\(queryWasEmpty) selectedRowIsOriginalApp=\(selApp == origPID) selected=\(model.selectedIndex) top3=\(top3) current=\(curDesc)")
        if !back {
            orig.activate()
            let restored = await waitUntil(1) { NSWorkspace.shared.frontmostApplication?.processIdentifier == origPID }
            check("restore original app (fallback)", CACurrentMediaTime(), restored, "")
        }

        // 8. Raise a window of the original app, then put the original window back.
        let windows = registry.items(of: .windows).filter { $0.id.key.hasPrefix("\(origPID):") }
        guard !windows.isEmpty else {
            report("SKIP raise window: original app has no window items")
            return
        }
        let other = windows.first { windowID($0) != origFocused } ?? windows[0]
        await raiseCheck(other, pid: origPID, name: "↵ raises a window of the original app")
        if let origFocused, windowID(other) != origFocused, let back = windows.first(where: { windowID($0) == origFocused }) {
            await raiseCheck(back, pid: origPID, name: "restore original focused window")
        }
    }

    private func fieldStability() async {
        let t = CACurrentMediaTime()
        guard let field = LauncherTextField.current else { return fail("field + height stable", t, "no field") }
        type("")
        try? await Task.sleep(for: .milliseconds(40))
        let top0 = panel.panel.frame.maxY
        let field0 = fieldScreenFrame(field)
        var problems: [String] = []
        var heights: [Int] = []
        for q in ["a", "ar", "art", "", "zzzzqq"] {
            await ensureShown("field step")
            type(q)
            // Same runloop turn as the keystroke: this is the frame the user would see.
            let sameTurnTop = panel.panel.frame.maxY
            let sameTurnField = fieldScreenFrame(field)
            try? await Task.sleep(for: .milliseconds(40))  // let SwiftUI report its geometry
            let f = panel.panel.frame
            let ff = fieldScreenFrame(field)
            let label = q.isEmpty ? "''" : q
            if !panel.isVisible {
                report("INFO \(label): panel lost key to another app mid-step; step not counted")
                continue
            }
            heights.append(Int(f.height))
            if sameTurnTop != top0 || f.maxY != top0 { problems.append("\(label): top moved") }
            if sameTurnField != field0 || ff != field0 { problems.append("\(label): field moved \(field0) -> \(ff)") }
            if !f.contains(ff) { problems.append("\(label): field outside panel") }
            let content = model.measuredContentHeight
            if abs(f.height - content) > 1 { problems.append("\(label): window \(Int(f.height)) != content \(Int(content)) (model \(Int(model.panelHeight)) rows=\(model.rows.count) list=\(Int(model.listHeight)) visible=\(panel.isVisible))") }
            let gap = f.height - model.measuredFooterFrame.maxY
            if gap < 0 || gap > 12 { problems.append("\(label): footer gap \(Int(gap))") }
            if q == "art" { await capture("rows") }
            if q == "zzzzqq" { await capture("empty") }
        }
        type("")
        check("field + height stable while typing", t, problems.isEmpty,
              "heights=\(heights) " + (problems.isEmpty ? "top, field, content and footer all held" : problems.joined(separator: "; ")))
    }

    /// Another app taking key hides the panel (by design). Re-show so the step measures the panel.
    private func ensureShown(_ step: String) async {
        guard !panel.isVisible else { return }
        report("INFO \(step): panel had been hidden (another app took key); showing again")
        panel.show(mode: .global, start: CACurrentMediaTime(), takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
    }

    private func fieldScreenFrame(_ field: NSView) -> NSRect {
        guard let w = field.window else { return .zero }
        return w.convertToScreen(field.convert(field.bounds, to: nil))
    }

    /// Captures our own panel with ScreenCaptureKit: the window alone (shows whether anything
    /// outside the rounded shape draws) and the screen region around it (desktop behind).
    private func capture(_ name: String) async {
        let dir = URL(fileURLWithPath: "/private/tmp/claude-501/s/419633447900/scratchpad/shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let win = content.windows.first(where: { $0.windowID == CGWindowID(panel.panel.windowNumber) }) else {
                return report("INFO capture \(name): panel window not in shareable content")
            }
            let scale = panel.panel.backingScaleFactor
            let cfg = SCStreamConfiguration()
            cfg.width = Int(win.frame.width * scale)
            cfg.height = Int(win.frame.height * scale)
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = false
            let alone = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg)
            write(alone, dir.appendingPathComponent("panel-\(name)-window.png"))

            if let display = content.displays.first(where: { $0.frame.intersects(win.frame) }) {
                let pad: CGFloat = 48
                let r = win.frame.insetBy(dx: -pad, dy: -pad).intersection(display.frame)
                let rcfg = SCStreamConfiguration()
                rcfg.sourceRect = r.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                rcfg.width = Int(r.width * scale)
                rcfg.height = Int(r.height * scale)
                rcfg.showsCursor = false
                let region = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: rcfg)
                write(region, dir.appendingPathComponent("panel-\(name)-onscreen.png"))
            }
            report("INFO capture \(name): saved")
        } catch {
            report("INFO capture \(name): failed (\(error.localizedDescription))")
        }
    }

    private func write(_ image: CGImage, _ url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    // MARK: Claude ⌘L / ⌘T (rows and URLs only; no claude:// link is opened)

    private func claudeModeSteps() async {
        var t = CACurrentMediaTime()
        panel.show(mode: .global, preset: .claudeSwitch, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        let cur = registry.currentClaudeSession()
        let rows = model.rows
        let allSessions = !rows.isEmpty && rows.allSatisfy { $0.item.kind == .session }
        let currentFirst = cur.map { rows.first?.item.id == $0.item.id } ?? false
        check("Claude ⌘L: switch session", t,
              model.scope == .claude && model.query.isEmpty && allSessions && currentFirst && (rows.count < 2 || model.selectedIndex == 1),
              "rows=\(rows.count) more=\(model.moreCount) currentFirst=\(currentFirst) currentByWindowTitle=\(cur?.exact ?? false) selected=\(model.selectedIndex)")
        panel.hide()

        t = CACurrentMediaTime()
        let folder = registry.newSessionFolder()
        panel.show(mode: .global, preset: .claudeNewSession(folder: folder), start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        let blank = model.rows.first?.item.url
        let blankOK = model.rows.count == 1 && blank == ClaudeModes.newSessionURL(text: "", folder: folder)
            && blank?.absoluteString.hasPrefix("claude://code/new") == true
        let text = "fix the flaky test"
        type(text)
        let r = model.rows
        let newOK = r.first?.item.url == ClaudeModes.newSessionURL(text: text, folder: folder)
            && r.first?.item.url?.absoluteString.hasPrefix("claude://code/new?q=fix%20the%20flaky%20test") == true
        let askOK = r.count >= 2 && r[1].item.url?.absoluteString == "claude://claude.ai/new?q=fix%20the%20flaky%20test"
        let asks = r.filter { $0.item.id.key == "ask" }.count
        let labelOK = model.selectedIndex == 0 && model.selectedRow.map(model.verbLabel) == "Start"
        check("Claude ⌘T: new session rows", t, blankOK && newOK && askOK && asks == 1 && labelOK,
              "blank=\(blankOK) new=\(newOK) ask=\(askOK) askRows=\(asks) rows=\(r.count) folderKnown=\(folder != nil) label=\(labelOK)")
        type("")
        panel.hide()
    }

    // MARK: Chrome

    /// Tabs arrive (AppleScript fallback without the extension), and ↵ on a tab row brings
    /// Chrome forward on that tab. Then the previous tab and the previous app are put back.
    private func chromeSteps() async {
        guard let chrome = ChromeIntegration.source else { return report("SKIP chrome: no Chrome source") }
        guard let chromeApp = NSRunningApplication.runningApplications(withBundleIdentifier: ChromeIntegration.bundleID).first else {
            return report("SKIP chrome: Chrome isn't running")
        }
        let prevApp = NSWorkspace.shared.frontmostApplication
        let viaExtension = chrome.isConnected
        var t = CACurrentMediaTime()
        if !viaExtension { await chrome.refreshNow() }
        _ = await waitUntil(3) { self.registry.items(of: .chrome).contains { $0.kind == .tab } }
        let tabs = registry.items(of: .chrome).filter { $0.kind == .tab }
        check(viaExtension ? "Chrome tabs (extension)" : "Chrome tabs (AppleScript fallback)", t, !tabs.isEmpty,
              "tabs=\(tabs.count)")
        guard !tabs.isEmpty else { return }

        let prev = await chrome.currentTab()
        guard let prev, let target = tabs.first(where: { $0.url != nil && $0.url != prev.url && !$0.title.isEmpty }) else {
            return report("SKIP chrome activation: needs two tabs with different URLs")
        }
        t = CACurrentMediaTime()
        panel.show(mode: .global, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        type(String(target.title.prefix(60)))
        guard let i = model.rows.firstIndex(where: { $0.item.id == target.id }) else {
            panel.hide()
            return fail("↵ activates a Chrome tab", t, "tab not in results (rows=\(model.rows.count))")
        }
        selectIndex(i)
        key(36, "\r")
        let switched = await waitAsync(3) {
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == chromeApp.processIdentifier
            let cur = await chrome.currentTab()
            return front && cur?.url == target.url && !self.panel.isVisible
        }
        check("↵ activates a Chrome tab", t, switched,
              "chromeFront=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == chromeApp.processIdentifier) panelHidden=\(!panel.isVisible)")

        // Put the previous tab back, then the previous app.
        t = CACurrentMediaTime()
        await chrome.refreshNow()
        try? await Task.sleep(for: .milliseconds(200))
        var restoredTab = false
        if let back = registry.items(of: .chrome).first(where: { $0.kind == .tab && $0.url == prev.url }) {
            try? await registry.perform(.activate, on: back)
            restoredTab = await waitAsync(2) { await chrome.currentTab()?.url == prev.url }
        }
        prevApp?.activate()
        let restoredApp = await waitUntil(1.5) { NSWorkspace.shared.frontmostApplication == prevApp }
        check("restore previous Chrome tab and app", t, restoredTab && restoredApp, "tab=\(restoredTab) app=\(restoredApp)")
    }

    private func waitAsync(_ seconds: Double, _ cond: @escaping @MainActor () async -> Bool) async -> Bool {
        let deadline = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < deadline {
            if await cond() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await cond()
    }

    private func raiseCheck(_ item: Item, pid: pid_t, name: String) async {
        let t = CACurrentMediaTime()
        panel.show(mode: .global, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        type(String(item.title.prefix(60)))
        guard let i = model.rows.firstIndex(where: { $0.item.id == item.id }) else {
            fail(name, t, "window not in results (rows=\(model.rows.count))")
            panel.hide()
            return
        }
        selectIndex(i)
        key(36, "\r")
        let wid = windowID(item)
        let ok = await waitUntil(1) {
            !self.panel.isVisible && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                && self.focusedWindowID(pid: pid) == wid
        }
        check(name, t, ok, "panelHidden=\(!panel.isVisible) appFront=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid) axFocusedMatches=\(focusedWindowID(pid: pid) == wid)")
    }

    // MARK: helpers

    private var onScreen: Bool {
        NSScreen.screens.contains { $0.visibleFrame.contains(panel.panel.frame) }
    }

    private var fieldIsFirstResponder: Bool {
        guard let field = LauncherTextField.current, let editor = panel.panel.firstResponder as? NSTextView else { return false }
        return editor.delegate === field
    }

    /// Replaces the text exactly as typing would: through the field editor.
    private func type(_ text: String) {
        guard let field = LauncherTextField.current else { return }
        if !fieldIsFirstResponder { panel.focusField() }
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.selectAll(nil)
        if text.isEmpty {
            editor.deleteBackward(nil)
        } else {
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
    }

    /// Delivers a key-down through the panel's own event path (not posted to the system).
    private func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) {
        guard let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.panel.windowNumber, context: nil, characters: chars,
            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
        else { return }
        panel.panel.sendEvent(e)
    }

    private func selectIndex(_ i: Int) {
        var guardCount = model.rows.count + 1
        while model.selectedIndex != i, guardCount > 0 {
            key(125, "\u{F701}")
            guardCount -= 1
        }
    }

    private func windowID(_ item: Item) -> CGWindowID? {
        item.id.key.split(separator: ":").last.flatMap { CGWindowID($0) }
    }

    private func appPID(of item: Item) -> pid_t? {
        if item.kind == .window { return item.id.key.split(separator: ":").first.flatMap { pid_t($0) } }
        guard let b = item.bundleID else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: b).first?.processIdentifier
    }

    private func focusedWindowID(pid: pid_t) -> CGWindowID? {
        let app = AXUIElementCreateApplication(pid)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &v) == .success, let v,
            CFGetTypeID(v) == AXUIElementGetTypeID()
        else { return nil }
        var id = CGWindowID(0)
        return _AXUIElementGetWindow(v as! AXUIElement, &id) == .success ? id : nil
    }

    private func waitUntil(_ seconds: Double, _ cond: @escaping @MainActor () -> Bool) async -> Bool {
        let deadline = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < deadline {
            if cond() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return cond()
    }

    private func ms(since t: CFTimeInterval) -> String { String(format: "%.0f ms", (CACurrentMediaTime() - t) * 1000) }

    private func check(_ name: String, _ t: CFTimeInterval, _ ok: Bool, _ detail: String) {
        if ok { passes += 1 } else { failures += 1 }
        report("\(ok ? "PASS" : "FAIL") \(name) (\(ms(since: t)))\(detail.isEmpty ? "" : " — " + detail)")
    }

    private func fail(_ name: String, _ t: CFTimeInterval, _ detail: String) { check(name, t == 0 ? CACurrentMediaTime() : t, false, detail) }

    private func report(_ line: String) {
        print("[self-test] " + line)
        Log.notice("self-test: " + line)
    }
}
