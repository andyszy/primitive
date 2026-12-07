import AppKit
import Carbon.HIToolbox
import LightspeedAppLogic
import LightspeedEngine
import QuartzCore
import SwiftUI
import os

/// Borderless, non-activating, key-capable panel. Keyboard navigation is routed here before
/// the text field sees it, so the field only ever receives typing.
final class LauncherPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    /// ⌘,: open Settings.
    var onSettings: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelController.width, height: 300),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let keyHandler, keyHandler(event) { return }
        super.sendEvent(event)
    }

    // ⌘-keys arrive here first (NSApplication tries key equivalents before sendEvent), so the
    // panel's own ⌘ commands (⌘1–⌘7, ⌘↵, ⌥⌘↵, ⌘⌫) run from here; then the standard editing
    // keys for the omnibox (an agent app has no Edit menu to route them); then swallow the
    // system beep for any other unhandled ⌘-key.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let onSettings,
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
            event.charactersIgnoringModifiers == ","
        {
            DispatchQueue.main.async { onSettings() }
            return true
        }
        if event.type == .keyDown, let keyHandler, keyHandler(event) { return true }
        if event.type == .keyDown, let action = Self.editAction(for: event),
            NSApp.sendAction(action, to: nil, from: self)
        {
            return true
        }
        return super.performKeyEquivalent(with: event) || event.modifierFlags.contains(.command)
    }

    static func editAction(for event: NSEvent) -> Selector? {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (mods, event.charactersIgnoringModifiers?.lowercased() ?? "") {
        case (.command, "a"): return #selector(NSText.selectAll(_:))
        case (.command, "c"): return #selector(NSText.copy(_:))
        case (.command, "x"): return #selector(NSText.cut(_:))
        case (.command, "v"): return #selector(NSText.paste(_:))
        case (.command, "z"): return Selector(("undo:"))
        case ([.command, .shift], "z"): return Selector(("redo:"))
        default: return nil
        }
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    static let width: CGFloat = 820
    private static let cornerRadius: CGFloat = 24

    let panel = LauncherPanel()
    let model: LauncherViewModel
    private let hosting: NSHostingView<LauncherView>
    private var glass: NSGlassEffectView!
    /// Regular glass, untinted: blurs what's behind (text stays readable over busy windows)
    /// while the desktop's colour comes through. Compared against .clear with 0.18 and 0.5
    /// black tints in self-test screenshots; .clear has no blur and the text behind bleeds in.
    static let glassStyle: NSGlassEffectView.Style = .regular
    static let glassTint: NSColor? = nil
    private var screenObserver: NSObjectProtocol?

    // Show-latency measurement: hotkey handler entry -> first vsync after the panel is ordered in.
    private var showStart: CFTimeInterval?
    private var commitLatency: Double = 0
    private var signpostState: OSSignpostIntervalState?
    private var displayLink: CADisplayLink?
    private(set) var latencies: [Double] = []
    var onLatency: ((Double) -> Void)?

    var isVisible: Bool { panel.isVisible }

    init(model: LauncherViewModel) {
        self.model = model
        hosting = NSHostingView(rootView: LauncherView(model: model))
        super.init()

        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear

        // Glass, clipped to the rounded shape by a clear container: nothing outside the
        // corners draws, so the window (and its shadow, which follows alpha) is the rounded rect.
        let glass = NSGlassEffectView()
        glass.cornerRadius = Self.cornerRadius
        glass.style = Self.glassStyle
        glass.tintColor = Self.glassTint
        glass.contentView = hosting
        glass.autoresizingMask = [.width, .height]
        self.glass = glass

        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 300))
        container.wantsLayer = true
        container.layer?.backgroundColor = .clear
        container.layer?.cornerRadius = Self.cornerRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        glass.frame = container.bounds
        container.addSubview(glass)
        panel.contentView = container
        panel.delegate = self
        panel.keyHandler = { [weak self] event in
            MainActor.assumeIsolated { self?.handleKey(event) ?? false }
        }
        model.requestHide = { [weak self] in self?.hide() }
        model.requestDismiss = { [weak self] in self?.dismiss() }
        model.layoutChanged = { [weak self] in self?.layoutChanged() }
        // Displays come and go (external monitor): re-place a visible panel on the mouse's
        // screen. Nothing caches a frame between shows; every show measures afresh.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.adoptScreenUnderMouse()
                self.place()
                Log.notice("screens changed: panel re-centered")
            }
        }

        warmUp()
    }

    /// Render once off-screen-equivalent (alpha 0) so the first real show doesn't pay for
    /// SwiftUI graph creation and glass pipeline setup.
    private func warmUp() {
        adoptScreenUnderMouse()
        model.prepareForShow(mode: .global)
        place()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    // MARK: show / hide

    /// Supplies "where the user is now" for flip-to-previous (set by the app delegate).
    var presentationSnapshot: (PanelPreset) -> Snapshot? = { _ in nil }

    /// The page window to give focus back to on Esc (set when summoned from a page).
    private weak var returnFocusTo: NSWindow?

    func show(
        mode: SummonMode, prefill: String? = nil, preset: PanelPreset = .none, start: CFTimeInterval, takeKey: Bool = true,
        origin: PageOrigin = .elsewhere, returnFocusTo: NSWindow? = nil
    ) {
        showStart = start
        self.returnFocusTo = returnFocusTo
        signpostState = Log.signposter.beginInterval("show")
        // Size before ordering front: no first-frame resize.
        adoptScreenUnderMouse()
        model.prepareForShow(mode: mode, prefill: prefill, snapshot: presentationSnapshot(preset), preset: preset, origin: origin)
        place()
        if takeKey {
            panel.makeKeyAndOrderFront(nil)
            focusField()
        } else {
            panel.orderFrontRegardless()
        }
        hosting.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        commitLatency = (CACurrentMediaTime() - start) * 1000
        startFrameProbe()
    }

    func hide() {
        returnFocusTo = nil
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    /// Esc: hide, and when summoned from a Lightspeed page, make that page key again.
    func dismiss() {
        let back = returnFocusTo
        hide()
        if let back, back.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            back.makeKeyAndOrderFront(nil)
        }
    }

    func focusField() {
        guard let field = LauncherTextField.current else { return }
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    // MARK: geometry

    /// The live screen list. Read on every show and screen change; never cached.
    private func liveScreens() -> [ScreenRect] {
        NSScreen.screens.map { ScreenRect(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    /// Picks the screen under the mouse and caps the panel at 60% of its visible height.
    /// Call before the model computes its layout.
    private func adoptScreenUnderMouse() {
        if let s = PanelGeometry.screen(containing: NSEvent.mouseLocation, in: liveScreens()) {
            model.maxPanelHeight = PanelGeometry.maxHeight(on: s)
        }
    }

    /// Where the top edge sits while the panel is visible. Set on show and on screen changes
    /// only; every resize hangs the panel from it, so the field never moves.
    private var anchorTop: CGFloat = 0
    private var anchorMidX: CGFloat = 0

    /// Centers the panel on the mouse's screen at the model's height and fixes the top edge.
    private func place() {
        let screens = liveScreens()
        guard let s = PanelGeometry.screen(containing: NSEvent.mouseLocation, in: screens) else { return }
        anchorTop = PanelGeometry.top(on: s)
        anchorMidX = s.visibleFrame.midX
        applyHeight(model.panelHeight)
    }

    /// The model's height changed (typing, selection growing a row, notices).
    private func layoutChanged() {
        guard panel.isVisible, abs(panel.frame.height - model.panelHeight.rounded()) > 0.5 else { return }
        applyHeight(model.panelHeight)
    }

    /// Frame and content in the same runloop turn, no animation, top edge fixed.
    private func applyHeight(_ height: CGFloat) {
        let f = PanelGeometry.frame(top: anchorTop, midX: anchorMidX, height: height)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            panel.setFrame(f, display: false, animate: false)
            panel.contentView?.frame = NSRect(origin: .zero, size: f.size)
            glass.frame = NSRect(origin: .zero, size: f.size)
            hosting.frame = NSRect(origin: .zero, size: f.size)
            hosting.layoutSubtreeIfNeeded()
        }
        if panel.isVisible { panel.displayIfNeeded() }
        panel.invalidateShadow()
    }

    // MARK: latency probe

    private func startFrameProbe() {
        displayLink?.invalidate()
        guard let view = panel.contentView else { return }
        let link = view.displayLink(target: self, selector: #selector(frameTick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func frameTick(_ link: CADisplayLink) {
        link.invalidate()
        displayLink = nil
        // AppleScript tab read (no extension) once the first frame is up, off the show's path.
        ChromeIntegration.refreshOnShow()
        guard let start = showStart else { return }
        showStart = nil
        let ms = (CACurrentMediaTime() - start) * 1000
        if let state = signpostState { Log.signposter.endInterval("show", state) }
        signpostState = nil
        latencies.append(ms)
        Log.notice(String(format: "show latency: %.1f ms to first frame (%.1f ms to commit)", ms, commitLatency))
        onLatency?(ms)
    }

    // MARK: keyboard

    func handleKey(_ e: NSEvent) -> Bool {
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if model.isInstructing {
            switch Int(e.keyCode) {
            case kVK_Escape: model.escape()
            case kVK_Return, kVK_ANSI_KeypadEnter: model.dispatchInstruction()
            case kVK_Delete where model.query.isEmpty: model.endInstruction()
            case kVK_Tab, kVK_UpArrow, kVK_DownArrow: break  // swallowed: no focus moves, no list
            default: return false  // typing goes to the field
            }
            return true
        }
        // ⌘L / ⌘T again while summoned from a page: back to the page (as ⌘L twice does in Chrome).
        if mods == .command, model.origin.pageID != nil,
            (Int(e.keyCode) == kVK_ANSI_L && model.mode.isAddressBar) || (Int(e.keyCode) == kVK_ANSI_T && model.mode == .chromeNewTab)
        {
            dismiss()
            return true
        }
        switch Int(e.keyCode) {
        case kVK_Escape:
            model.escape()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            model.activateSelected(mods.contains(.command) ? .command : mods.contains(.option) ? .option : .primary)
        case kVK_DownArrow:
            model.move(1)
        case kVK_UpArrow:
            model.move(-1)
        case kVK_ANSI_N where mods == .control:
            model.move(1)
        case kVK_ANSI_P where mods == .control:
            model.move(-1)
        case kVK_Delete where mods == .command:
            model.closeSelected()
        case kVK_Tab:
            // ⇥ attaches an instruction to the selected row (scopes are ⌘1–⌘6 and the chips).
            if !mods.contains(.shift) { model.beginInstruction() }
        default:
            // ⌘1–⌘7 jump to a chip. (A `where` on a multi-pattern case would only guard the last one.)
            let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7]
            guard mods == .command, let i = digits.firstIndex(of: Int(e.keyCode)), let s = Scope.at(i)
            else { return false }
            model.setScope(s)
        }
        return true
    }

    // MARK: debug

    /// Writes the SwiftUI content (without the glass backdrop) to a PNG. Debug only.
    func writeSnapshot(to url: URL) {
        let bounds = hosting.bounds
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        hosting.cacheDisplay(in: bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
            Log.notice("snapshot written to \(url.path)")
        }
    }
}
