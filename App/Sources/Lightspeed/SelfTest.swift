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
            await instructSteps()
            await adoptionSteps()
            await browserSteps()
            await chromeSteps()
            let line = "\(failures == 0 ? "PASS" : "FAIL") self-test: \(passes) passed, \(failures) failed, \(ms(since: started)) total"
            report(line)
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    /// `--real-dispatch-test`: one real dispatch through the panel to the Finder app row, with the
    /// real dispatcher (opens Claude, auto-sends if on). Run by hand only; never in `--self-test`.
    func runRealDispatch(instruction: String) {
        Task { @MainActor in
            _ = await waitUntil(8) { self.registry.allSourcesPublished }
            try? await Task.sleep(for: .milliseconds(500))
            if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
                finder.activate()
                _ = await waitUntil(2) { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" }
            }
            report("INFO real dispatch: frontmost before isFinder=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder") autoSend=\(Dispatchers.autoSend)")
            let t = CACurrentMediaTime()
            panel.show(mode: .global, start: t, takeKey: true)
            _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
            type("Finder")
            guard let j = model.rows.firstIndex(where: { $0.item.kind == .app && $0.item.bundleID == "com.apple.finder" }) else {
                panel.hide()
                fail("real dispatch", t, "no Finder app row")
                return
            }
            selectIndex(j)
            key(48, "\t")
            type(instruction)
            var result: Result<DispatchReceipt, any Error>?
            model.onDispatched = { result = $1 }
            key(36, "\r")
            _ = await waitUntil(5) { result != nil }
            switch result {
            case .success: report("INFO real dispatch: link opened; waiting for auto-send")
            case .failure(let e): report("INFO real dispatch: failed: \(e.localizedDescription)")
            case nil: report("INFO real dispatch: no result in 5 s")
            }
            model.onDispatched = nil
            try? await Task.sleep(for: .seconds(9))
            report("INFO real dispatch: frontmost after isFinder=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder") isClaude=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == ClaudeAutoSender.bundleID)")
            fflush(stdout)
            exit(0)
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
        key(21, "4", .command)  // ⌘4 = Windows
        let after4 = model.scope
        key(18, "1", .command)
        check("⌘4 and ⌘1 (⇥ no longer changes scope)", CACurrentMediaTime(), after4 == .windows && model.scope == .all, "")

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

    // MARK: ⇥ instruct mode (dispatches go to a temp outbox through LoggingDispatcher)

    private struct SearchState: Equatable {
        var query: String, scope: Scope, selected: Int, rowIDs: [String], field: String
    }

    private var searchState: SearchState {
        SearchState(query: model.query, scope: model.scope, selected: model.selectedIndex,
                    rowIDs: model.rows.map(\.id), field: LauncherTextField.current?.stringValue ?? "?")
    }

    /// Top edge and the field's vertical position held; window == content; footer at the bottom.
    private func geometryProblems(top: CGFloat, fieldY: ClosedRange<CGFloat>, _ label: String) -> [String] {
        guard let field = LauncherTextField.current else { return ["\(label): no field"] }
        var p: [String] = []
        let f = panel.panel.frame
        let ff = fieldScreenFrame(field)
        if f.maxY != top { p.append("\(label): top moved") }
        if ff.minY...ff.maxY != fieldY { p.append("\(label): field moved vertically") }
        if !f.contains(ff) { p.append("\(label): field outside panel") }
        if abs(f.height - model.measuredContentHeight) > 1 { p.append("\(label): window \(Int(f.height)) != content \(Int(model.measuredContentHeight))") }
        let gap = f.height - model.measuredFooterFrame.maxY
        if gap < 0 || gap > 12 { p.append("\(label): footer gap \(Int(gap))") }
        return p
    }

    private func instructSteps() async {
        let outbox = FileManager.default.temporaryDirectory.appendingPathComponent("lightspeed-selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outbox) }
        // The real claude:// link is never opened here: the opener only records it.
        let opened = OpenedURLs()
        // Records adoption watches instead of watching real Chrome.
        let fakeAdoption = FakeAdoption()
        var openFails = false
        model.makeDispatcher = {
            let fail = openFails
            return ClaudeAppDispatcher(outbox: outbox, open: { url in
                if fail { throw DispatchError("Couldn't open Claude (self-test).") }
                opened.append(url)
            }, sender: nil, adoption: fakeAdoption)
        }
        model.dispatchStore = DispatchStore(directory: outbox)
        var last: (DispatchRequest, Result<DispatchReceipt, any Error>)?
        model.onDispatched = { last = ($0, $1) }
        defer {
            model.makeDispatcher = { Dispatchers.current() }
            model.dispatchStore = Dispatchers.store
            model.onDispatched = nil
        }

        // Tab row.
        if let tab = registry.items(of: .chrome).first(where: { $0.kind == .tab && !$0.title.isEmpty }) {
            var t = CACurrentMediaTime()
            panel.show(mode: .global, start: t, takeKey: true)
            _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
            type(String(tab.title.prefix(40)))
            guard let i = model.rows.firstIndex(where: { $0.item.id == tab.id }) else {
                panel.hide()
                return fail("⇥ instruct on a Chrome tab", t, "tab not in results")
            }
            selectIndex(i)
            try? await Task.sleep(for: .milliseconds(40))
            guard let field = LauncherTextField.current else { return }
            let top = panel.panel.frame.maxY
            let ff = fieldScreenFrame(field)
            let fieldY = ff.minY...ff.maxY
            let before = searchState
            var problems: [String] = []
            key(48, "\t")
            try? await Task.sleep(for: .milliseconds(40))
            let entered = model.isInstructing && model.instructTarget?.id == tab.id && model.query.isEmpty && field.stringValue.isEmpty
            problems += geometryProblems(top: top, fieldY: fieldY, "enter")
            type("Summarise this page")
            await capture("instruct")
            model.endInstruction()  // what ⌫ on an empty instruction does (Esc now dismisses)
            try? await Task.sleep(for: .milliseconds(40))
            let restored = !model.isInstructing && searchState == before
            problems += geometryProblems(top: top, fieldY: fieldY, "leave")
            check("⇥ instruct on a Chrome tab, leaving restores", t, entered && restored && problems.isEmpty,
                  "entered=\(entered) restored=\(restored) " + (problems.isEmpty ? "top, field, content and footer held" : problems.joined(separator: "; ")))

            t = CACurrentMediaTime()
            key(48, "\t")
            key(36, "\r")  // empty: nothing
            let emptyIgnored = model.isInstructing && panel.isVisible
            type("Summarise this page")
            last = nil
            key(36, "\r")
            let done = await waitUntil(2) { last != nil }
            var ok = false
            var detail = "emptyIgnored=\(emptyIgnored) dispatched=\(done)"
            if done, let (req, result) = last, case .success(let receipt) = result {
                let text = (try? String(contentsOfFile: receipt.reference, encoding: .utf8)) ?? ""
                let idLine = ChromeTabKey.parse(tab.id.key).tabID.map { "- Chrome tab id: \($0)" } ?? "- Chrome tab id: unknown"
                ok = req.kind == .newSession && req.prompt.hasPrefix("Summarise this page\n\nTarget\n")
                    && text.contains(req.prompt) && req.prompt.contains(idLine)
                    && req.prompt.contains("- URL: \(tab.url?.absoluteString ?? "unknown")")
                    && !panel.isVisible && model.dispatchStore.all.count == 1
                detail += " promptChars=\(req.prompt.count) outboxFile=\(!text.isEmpty) stored=\(model.dispatchStore.all.count) panelHidden=\(!panel.isVisible)"
            }
            let url = opened.last
            let comps = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            let q = comps?.queryItems?.first { $0.name == "q" }?.value
            let urlOK = opened.count == 1 && url?.scheme == "claude" && url?.host() == "code" && url?.path() == "/new"
                && comps?.queryItems?.count == 1 && q != nil && q == last?.0.prompt
            let tabKey = ChromeTabKey.parse(tab.id.key)
            // An extension tab starts one adoption watch (before the link opens); an AppleScript tab none.
            let adoptOK = tabKey.tabID == nil ? fakeAdoption.watched.isEmpty
                : (fakeAdoption.watched.count == 1 && fakeAdoption.watched.first?.tab == tabKey.tabID && fakeAdoption.watched.first?.profile == tabKey.profileID)
            detail += " urlShape=\(urlOK) opened=\(opened.count) adoptionWatch=\(adoptOK)"
            check("↵ opens a new Claude session with the prompt", t, emptyIgnored && ok && urlOK && adoptOK, detail)

            // A failed open keeps the panel up with the error in the footer.
            t = CACurrentMediaTime()
            panel.show(mode: .global, start: t, takeKey: true)
            _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
            type(String(tab.title.prefix(40)))
            if let j = model.rows.firstIndex(where: { $0.item.id == tab.id }) { selectIndex(j) }
            key(48, "\t")
            type("Summarise this page")
            openFails = true
            last = nil
            key(36, "\r")
            let failed = await waitUntil(2) { last != nil }
            try? await Task.sleep(for: .milliseconds(40))
            let kept = failed && panel.isVisible && model.isInstructing && model.dispatchError != nil && model.query == "Summarise this page"
            let footerOK = model.measuredFooterFrame.height > 0
            let failDetail = "failed=\(failed) visible=\(panel.isVisible) instructing=\(model.isInstructing) error=\(model.dispatchError != nil) opened=\(opened.count)"
            await capture("dispatch-error")
            openFails = false
            key(53, "\u{1B}")
            check("failed dispatch keeps the panel open with the error", t, kept && footerOK && opened.count == 1, failDetail)
            type("")
            panel.hide()
        } else {
            report("SKIP instruct on a tab: no Chrome tab items")
        }

        // ⌫ on an empty instruction backs out (app row); a Claude session row takes no instruction.
        var t = CACurrentMediaTime()
        panel.show(mode: .global, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        type("Finder")
        if let j = model.rows.firstIndex(where: { $0.item.kind == .app }) { selectIndex(j) }
        let before = searchState
        key(48, "\t")
        let entered = model.isInstructing
        type("x")
        type("")
        key(51, "\u{7F}")  // ⌫ on the now-empty field
        let backedOut = !model.isInstructing && searchState == before
        check("⇥ on an app, ⌫ on an empty instruction backs out", t, entered && backedOut, "entered=\(entered) backedOut=\(backedOut)")
        type("")
        key(20, "3", .command)
        if let session = model.selectedRow?.item, session.kind == .session {
            t = CACurrentMediaTime()
            let q = model.query
            key(48, "\t")
            check("⇥ on a Claude session does nothing", t, !model.isInstructing && model.query == q, "")
        } else {
            report("SKIP ⇥ on a session: no Claude sessions")
        }
        panel.hide()

        // A web row takes no instruction.
        t = CACurrentMediaTime()
        panel.show(mode: .global, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        type("zzzzqq")
        let isWeb = model.selectedRow?.item.kind == .web
        key(48, "\t")
        check("⇥ on a web row does nothing", t, isWeb && !model.isInstructing && model.query == "zzzzqq", "")
        type("")
        panel.hide()
    }

    // MARK: tab adoption (fake snapshots; no real group moves)

    private func adoptionSteps() async {
        let t = CACurrentMediaTime()
        let box = FakeMembership()
        let moves = FakeMoves()
        let w = AdoptionWatcher(
            membership: { await box.get() },
            group: { pid, tab, anchor in await moves.add(pid, tab, anchor); return 9 },
            window: 1.0, pollInterval: .milliseconds(50))
        var lines: [String] = []
        w.onOutcome = { lines.append($0) }
        await box.set(["p": [TabGroupInfo(tabId: 10, groupId: -1), TabGroupInfo(tabId: 11, groupId: 5)]])
        await w.watch(profileID: "p", tabId: 10)
        try? await Task.sleep(for: .milliseconds(200))
        let quietBefore = await moves.calls.isEmpty && w.pendingCount == 1
        await box.set(["p": [TabGroupInfo(tabId: 10, groupId: -1), TabGroupInfo(tabId: 11, groupId: 5), TabGroupInfo(tabId: 20, groupId: 9)]])
        _ = await waitUntil(2) { !lines.isEmpty }
        let calls = await moves.calls
        let adopted = calls.count == 1 && calls.first?.0 == "p" && calls.first?.1 == 10 && calls.first?.2 == 20 && w.pendingCount == 0
        check("adoption: a new group in the tab's profile pulls the tab in once", t, quietBefore && adopted,
              "quietBefore=\(quietBefore) moves=\(calls.count) pending=\(w.pendingCount)")

        let t2 = CACurrentMediaTime()
        lines = []
        await w.watch(profileID: "p", tabId: 11)
        _ = await waitUntil(3) { !lines.isEmpty }
        let timedOut = lines.first?.contains("no new group") == true
        await w.watch(profileID: "p", tabId: 10)
        lines = []
        await box.set(["p": [TabGroupInfo(tabId: 11, groupId: 5)]])
        _ = await waitUntil(2) { !lines.isEmpty }
        let closed = lines.first?.contains("tab closed") == true
        let movesAfter = await moves.calls.count
        check("adoption: stops on timeout and when the tab closes, without moving anything", t2,
              timedOut && closed && movesAfter == 1 && w.pendingCount == 0, "timedOut=\(timedOut) closed=\(closed) moves=\(movesAfter)")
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

    // MARK: Lightspeed's built-in browser (a local file page and https://example.com; every page it opens is closed)

    private func browserSteps() async {
        let browser = Browser.shared
        let prevApp = NSWorkspace.shared.frontmostApplication
        let savedEngine = UserDefaults.standard.string(forKey: BrowserEngine.defaultsKey)
        let before = Set(browser.pages.map(\.id))
        defer {
            if let savedEngine { UserDefaults.standard.set(savedEngine, forKey: BrowserEngine.defaultsKey) }
            else { UserDefaults.standard.removeObject(forKey: BrowserEngine.defaultsKey) }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lightspeed-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("page.html")
        let html = """
            <!doctype html><html><head><meta charset="utf-8"><title>Lightspeed self-test page</title></head>
            <body style="font:16px -apple-system;padding:40px"><h1>Lightspeed self-test page</h1>
            <p>A local page opened by the self-test.</p><input id="f" placeholder="type here" style="font-size:16px;padding:6px"></body></html>
            """
        try? html.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Open a page: it is key, and it shows up as a row.
        var t = CACurrentMediaTime()
        let page = browser.open(file)
        let loaded = await waitUntil(5) { page.webView.title == "Lightspeed self-test page" && !page.webView.isLoading }
        let isKey = await waitUntil(2) { page.window.isKeyWindow && NSApp.isActive }
        check("browser: a page opens in its own window and is key", t, loaded && isKey,
              "loaded=\(loaded) key=\(page.window.isKeyWindow) appActive=\(NSApp.isActive) tabbing=\(page.window.tabbingMode == .disallowed) inspectable=\(page.webView.isInspectable)")
        t = CACurrentMediaTime()
        let published = await waitUntil(2) { self.registry.items(of: .browser).contains { $0.id == page.itemID && $0.title == "Lightspeed self-test page" } }
        let row = registry.items(of: .browser).first { $0.id == page.itemID }
        check("browser: the page is a .tab item from source browser", t,
              published && row?.kind == .tab && row?.isOpen == true && row?.badge == "Lightspeed" && row?.bundleID == "dev.lightspeed.app",
              "items=\(registry.items(of: .browser).count)")

        // 2. Typing goes into the page's field (in-process key events, through the window).
        t = CACurrentMediaTime()
        _ = try? await page.webView.evaluateJavaScript("document.getElementById('f').focus(); true")
        for (code, ch) in [(UInt16(0), "a"), (UInt16(11), "b"), (UInt16(8), "c")] {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: page.window.windowNumber, context: nil, characters: ch,
                                        charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) {
                NSApp.sendEvent(e)
            }
        }
        let typed = await waitAsync(2) { (try? await page.webView.evaluateJavaScript("document.getElementById('f').value")) as? String == "abc" }
        let responderInWeb = (page.window.firstResponder as? NSView)?.isDescendant(of: page.webView) ?? false
        check("browser: a page window takes typing", t, typed && responderInWeb, "typed=\(typed) firstResponderInWebView=\(responderInWeb)")
        await captureWindow(page.window, "page-window")

        // 3. Search finds it; the Tabs scope counts it.
        t = CACurrentMediaTime()
        panel.show(mode: .global, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        type("Lightspeed self-test page")
        let found = model.rows.contains { $0.item.id == page.itemID }
        let tabsCount = model.counts[.tabs] ?? 0
        panel.hide()
        check("browser: search lists the page; Tabs scope counts it", t, found && tabsCount >= 1, "found=\(found) tabs=\(tabsCount)")

        // 4. ⌘L in the page: the panel in address-bar mode with the page's URL.
        browser.activate(pageID: page.id)
        _ = await waitUntil(2) { page.window.isKeyWindow }
        t = CACurrentMediaTime()
        pageKey(page, 37, "l")  // ⌘L
        let bar = await waitUntil(1.5) { self.panel.isVisible && self.panel.panel.isKeyWindow && self.model.mode.isAddressBar }
        check("browser: ⌘L in a page shows the panel with its URL", t,
              bar && model.query == file.absoluteString && model.origin == .lightspeedPage(page.id) && model.rows.first?.verb == .reload,
              "visible=\(panel.isVisible) addressBar=\(model.mode.isAddressBar) prefillIsURL=\(model.query == file.absoluteString) fromPage=\(model.origin.pageID == page.id) firstIsReload=\(model.rows.first?.verb == .reload)")
        try? await Task.sleep(for: .milliseconds(400))  // let the panel's glass composite before capturing
        report("INFO cmdL panel: visible=\(panel.isVisible) onPageScreen=\(panel.panel.screen == page.window.screen) overlapsPage=\(panel.panel.frame.intersects(page.window.frame))")
        await captureRegion(around: page.window, "cmdL-over-page")

        // 4b. ↵ on "Reload this page" reloads the local page in place (never another browser).
        t = CACurrentMediaTime()
        let reloadRow = model.rows.first
        let reloadRoute = reloadRow?.item.url.map { ChromeIntegration.route($0, verb: reloadRow!.verb, key: .primary, mode: model.mode, origin: model.origin) }
        if reloadRoute == .lightspeedNavigate(pageID: page.id) {
            key(36, "\r")
            let stayed = await waitUntil(3) { !self.panel.isVisible && page.webView.url?.isFileURL == true && !page.webView.isLoading && page.window.isKeyWindow }
            check("browser: Reload this page reloads the page in place", t,
                  stayed && reloadRow?.item.title == "Reload this page" && browser.pages.count == before.count + 1,
                  "stayed=\(stayed) title=\(reloadRow?.item.title == "Reload this page") pages=\(browser.pages.count - before.count)")
        } else {
            panel.hide()
            fail("browser: Reload this page reloads the page in place", t, "route=\(String(describing: reloadRoute)); ↵ skipped")
        }
        pageKey(page, 37, "l")
        _ = await waitUntil(1.5) { self.panel.isVisible && self.panel.panel.isKeyWindow }

        // 5. Esc gives focus back to the page.
        t = CACurrentMediaTime()
        for _ in 0..<3 where panel.isVisible { key(53, "\u{1B}") }
        let back = await waitUntil(1.5) { !self.panel.isVisible && page.window.isKeyWindow }
        check("browser: Esc from the panel returns focus to the page", t, back, "panelHidden=\(!panel.isVisible) pageKey=\(page.window.isKeyWindow)")

        // 6. ⌘L, type a URL, ↵: the same page navigates.
        t = CACurrentMediaTime()
        pageKey(page, 37, "l")
        _ = await waitUntil(1.5) { self.panel.isVisible && self.panel.panel.isKeyWindow }
        type("https://example.com")
        let goRow = model.selectedRow
        let label = goRow?.item.subtitle
        key(36, "\r")
        let navigated = await waitUntil(10) { page.webView.url?.host() == "example.com" && page.webView.title == "Example Domain" }
        let rowUpdated = await waitUntil(2) { self.registry.items(of: .browser).first { $0.id == page.itemID }?.subtitle == "example.com" }
        check("browser: ⌘L ↵ navigates the current page", t,
              navigated && rowUpdated && goRow?.verb == .goInCurrentTab && label == "in this page" && browser.pages.count == before.count + 1 && page.window.isKeyWindow,
              "navigated=\(navigated) rowUpdated=\(rowUpdated) verbGo=\(goRow?.verb == .goInCurrentTab) label=\(label == "in this page") pages=\(browser.pages.count - before.count) key=\(page.window.isKeyWindow)")

        // 7. ⌘[ / ⌘] and ⌘R.
        t = CACurrentMediaTime()
        pageKey(page, 33, "[")
        let wentBack = await waitUntil(5) { page.webView.url?.isFileURL == true && !page.webView.isLoading }
        let canForward = page.webView.canGoForward
        pageKey(page, 30, "]")
        let wentForward = await waitUntil(8) { page.webView.url?.host() == "example.com" && !page.webView.isLoading }
        pageKey(page, 15, "r")
        let reloaded = await waitUntil(8) { page.webView.isLoading == false && page.webView.url?.host() == "example.com" }
        check("browser: ⌘[ ⌘] ⌘R", t, wentBack && wentForward && reloaded, "back=\(wentBack) canForward=\(canForward) forward=\(wentForward) reload=\(reloaded) key=\(page.window.isKeyWindow)")

        // 8. ⌘T in the page: new-page mode, routed to a new Lightspeed page.
        t = CACurrentMediaTime()
        pageKey(page, 17, "t")
        _ = await waitUntil(1.5) { self.panel.isVisible && self.model.mode == .chromeNewTab }
        type("example.com/?lightspeed-selftest=t")
        let newRow = model.selectedRow
        let newRoute = newRow?.item.url.map { ChromeIntegration.route($0, verb: newRow!.verb, key: .primary, mode: model.mode, origin: model.origin) }
        check("browser: ⌘T in a page offers a new Lightspeed page", t,
              model.origin == .lightspeedPage(page.id) && newRow?.item.subtitle == "new Lightspeed page" && newRoute == .lightspeedNewPage,
              "fromPage=\(model.origin.pageID == page.id) label=\(newRow?.item.subtitle == "new Lightspeed page") route=\(String(describing: newRoute))")
        for _ in 0..<3 where panel.isVisible { key(53, "\u{1B}") }
        _ = await waitUntil(1) { page.window.isKeyWindow }

        // 9. The engine switch routes "Open <url>" from ⌘Space.
        t = CACurrentMediaTime()
        UserDefaults.standard.set("lightspeed", forKey: BrowserEngine.defaultsKey)
        panel.show(mode: .global, start: t, takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        type("https://example.com/?lightspeed-selftest=1")
        let lsRow = model.selectedRow
        let lsLabel = lsRow?.item.subtitle
        let count0 = browser.pages.count
        // Press ↵ only if it is certain to open a Lightspeed page (never another browser).
        let lsPlan = lsRow.map { BrowserRouting.adjust(ActionPlanner.plan(verb: $0.verb, item: $0.item, key: .primary, supported: registry.supportedActions(for: $0.item)), item: $0.item, engine: Browser.engine, origin: model.origin) }
        var lsRoute: URLRoute?
        if case .openURL(let u)? = lsPlan, let r = lsRow { lsRoute = ChromeIntegration.route(u, verb: r.verb, key: .primary, mode: model.mode, origin: model.origin) }
        if lsRoute == .lightspeedNewPage { key(36, "\r") } else { panel.hide(); report("INFO engine switch: ↵ skipped, route=\(String(describing: lsRoute))") }
        let opened = await waitUntil(8) { browser.pages.count == count0 + 1 && browser.pages.last?.webView.url?.query() == "lightspeed-selftest=1" }
        let second = browser.pages.last
        let secondKey = await waitUntil(2) { second?.window.isKeyWindow == true }
        UserDefaults.standard.set("chrome", forKey: BrowserEngine.defaultsKey)
        panel.show(mode: .global, start: CACurrentMediaTime(), takeKey: true)
        _ = await waitUntil(1) { self.panel.panel.isKeyWindow }
        type("https://example.com/?lightspeed-selftest=2")
        let chRow = model.selectedRow
        let chRoute = chRow?.item.url.map { ChromeIntegration.route($0, verb: chRow!.verb, key: .primary, mode: .global, origin: .elsewhere) }
        let chLabel = chRow?.item.subtitle
        panel.hide()  // never ↵ here: that would open a Chrome tab
        check("browser: engine switch routes Open <url>", t,
              lsLabel == "in Lightspeed" && opened && secondKey && chLabel == "in Google Chrome" && chRoute != .lightspeedNewPage,
              "lightspeed: label=\(lsLabel == "in Lightspeed") opened=\(opened) key=\(secondKey); chrome: label=\(chLabel == "in Google Chrome") route=\(String(describing: chRoute))")
        await captureWindow(second?.window ?? page.window, "page-window-example")

        // 10. A load failure shows the error page.
        t = CACurrentMediaTime()
        let bad = browser.open(URL(string: "https://lightspeed-selftest.invalid/")!)
        let errored = await waitUntil(10) { bad.failedURL != nil && bad.webView.title == "Can\u{2019}t open this page" }
        let badItem = await waitUntil(2) { self.registry.items(of: .browser).first { $0.id == bad.itemID }?.url?.host() == "lightspeed-selftest.invalid" }
        check("browser: a failed load shows the error page", t, errored && badItem, "errorPage=\(errored) itemKeepsURL=\(badItem)")

        // 11. ⌘W closes each page, and its row goes.
        t = CACurrentMediaTime()
        let mine = browser.pages.filter { !before.contains($0.id) }
        for p in mine {
            browser.activate(pageID: p.id)
            _ = await waitUntil(1) { p.window.isKeyWindow }
            pageKey(p, 13, "w")
        }
        let closed = await waitUntil(3) {
            browser.pages.allSatisfy { before.contains($0.id) }
                && !self.registry.items(of: .browser).contains { item in mine.contains { $0.itemID == item.id } }
        }
        check("browser: ⌘W closes the page and its row disappears", t, closed,
              "closedByCmdW=\(mine.count - browser.pages.filter { !before.contains($0.id) }.count)/\(mine.count)")
        browser.closeAll(browser.pages.filter { !before.contains($0.id) })
        prevApp?.activate()
        _ = await waitUntil(1.5) { NSWorkspace.shared.frontmostApplication == prevApp }
    }

    /// A ⌘-key to a page window through the app's own event path (key equivalents).
    private func pageKey(_ page: PageWindowController, _ code: UInt16, _ ch: String) {
        guard let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: page.window.windowNumber, context: nil, characters: ch,
            charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)
        else { return }
        NSApp.sendEvent(e)
    }

    /// One of our own windows, alone.
    private func captureWindow(_ window: NSWindow, _ name: String) async {
        let dir = URL(fileURLWithPath: "/private/tmp/claude-501/s/419633447900/scratchpad/shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let win = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
                return report("INFO capture \(name): window not in shareable content")
            }
            let cfg = SCStreamConfiguration()
            cfg.width = Int(win.frame.width * window.backingScaleFactor)
            cfg.height = Int(win.frame.height * window.backingScaleFactor)
            cfg.showsCursor = false
            let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg)
            write(img, dir.appendingPathComponent("\(name).png"))
            report("INFO capture \(name): saved")
        } catch {
            report("INFO capture \(name): failed (\(error.localizedDescription))")
        }
    }

    /// The screen where a window is, everything on top included (the panel over a page).
    private func captureRegion(around window: NSWindow, _ name: String) async {
        let dir = URL(fileURLWithPath: "/private/tmp/claude-501/s/419633447900/scratchpad/shots", isDirectory: true)
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let win = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }),
                let display = content.displays.first(where: { $0.frame.intersects(win.frame) })
            else { return report("INFO capture \(name): window not in shareable content") }
            let panelFrame = content.windows.first(where: { $0.windowID == CGWindowID(panel.panel.windowNumber) })?.frame ?? win.frame
            let r = win.frame.union(panelFrame).insetBy(dx: -24, dy: -24).intersection(display.frame)
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = r.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            cfg.width = Int(r.width * window.backingScaleFactor)
            cfg.height = Int(r.height * window.backingScaleFactor)
            cfg.showsCursor = false
            let img = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg)
            write(img, dir.appendingPathComponent("\(name).png"))
            report("INFO capture \(name): saved")
        } catch {
            report("INFO capture \(name): failed (\(error.localizedDescription))")
        }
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
        // ⌘-keys go through the app, as real ones do (key equivalents are tried first).
        if mods.contains(.command) { NSApp.sendEvent(e) } else { panel.panel.sendEvent(e) }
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

/// URLs the self-test's dispatcher would have opened.
final class OpenedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func append(_ url: URL) { lock.withLock { urls.append(url) } }
    var last: URL? { lock.withLock { urls.last } }
    var count: Int { lock.withLock { urls.count } }
}

@MainActor final class FakeAdoption: AdoptionStarting {
    private(set) var watched: [(profile: String, tab: Int)] = []
    func watch(profileID: String, tabId: Int) async { watched.append((profileID, tabId)) }
    func cancel(tabId: Int) { watched.removeAll { $0.tab == tabId } }
}

actor FakeMembership {
    private var value: [String: [TabGroupInfo]] = [:]
    func set(_ v: [String: [TabGroupInfo]]) { value = v }
    func get() -> [String: [TabGroupInfo]] { value }
}

actor FakeMoves {
    private(set) var calls: [(String, Int, Int)] = []
    func add(_ p: String, _ t: Int, _ a: Int) { calls.append((p, t, a)) }
}
