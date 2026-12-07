import AppKit
import Carbon.HIToolbox
import LightspeedEngine
import QuartzCore
import SwiftUI
import os

/// Borderless, non-activating, key-capable panel. Keyboard navigation is routed here before
/// the text field sees it, so the field only ever receives typing.
final class LauncherPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?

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

    // Swallow the system beep for unhandled ⌘-keys.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || event.modifierFlags.contains(.command)
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    static let width: CGFloat = 820
    private static let cornerRadius: CGFloat = 24

    let panel = LauncherPanel()
    let model: LauncherViewModel
    private let hosting: NSHostingView<LauncherView>
    private var topY: CGFloat = 0
    private var lastContentHeight: CGFloat = 0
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

        hosting.sizingOptions = [.intrinsicContentSize]
        let glass = NSGlassEffectView()
        glass.cornerRadius = Self.cornerRadius
        glass.contentView = hosting
        panel.contentView = glass
        panel.delegate = self
        panel.keyHandler = { [weak self] event in
            MainActor.assumeIsolated { self?.handleKey(event) ?? false }
        }
        model.requestHide = { [weak self] in self?.hide() }
        model.contentHeightChanged = { [weak self] h in self?.setContentHeight(h) }
        // Displays come and go (external monitor): re-place a visible panel on the mouse's
        // screen. Nothing caches a frame between shows; every show measures afresh.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.position(height: self.panel.frame.height)
                Log.notice("screens changed: panel re-centered")
            }
        }

        warmUp()
    }

    /// Render once off-screen-equivalent (alpha 0) so the first real show doesn't pay for
    /// SwiftUI graph creation and glass pipeline setup.
    private func warmUp() {
        model.prepareForShow(mode: .global)
        position(height: fittingHeight())
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    // MARK: show / hide

    func show(mode: SummonMode, prefill: String? = nil, start: CFTimeInterval, takeKey: Bool = true) {
        showStart = start
        signpostState = Log.signposter.beginInterval("show")
        model.prepareForShow(mode: mode, prefill: prefill)
        position(height: fittingHeight())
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
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    func focusField() {
        guard let field = LauncherTextField.current else { return }
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    // MARK: geometry

    /// The SwiftUI content's own height for the current model state. The hosting view
    /// publishes it as its intrinsic size; the last value from onGeometryChange backs it up.
    private func fittingHeight() -> CGFloat {
        hosting.layoutSubtreeIfNeeded()
        let h = hosting.intrinsicContentSize.height
        return h > 0 ? h : max(lastContentHeight, 120)
    }

    private func position(height: CGFloat) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        // Top edge sits 15% down the visible frame: the panel lives in the upper third.
        topY = vf.maxY - (vf.height * 0.15).rounded()
        let frame = NSRect(x: (vf.midX - Self.width / 2).rounded(), y: topY - height, width: Self.width, height: height)
        panel.setFrame(frame, display: false)
    }

    /// Keeps the top edge fixed while the list grows or shrinks.
    private func setContentHeight(_ h: CGFloat) {
        let h = h.rounded()
        if h > 0 { lastContentHeight = h }
        guard h > 0, abs(panel.frame.height - h) > 0.5 else { return }
        var f = panel.frame
        if topY == 0 { topY = f.maxY }
        f.size.height = h
        f.origin.y = topY - h
        panel.setFrame(f, display: panel.isVisible)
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

    private func handleKey(_ e: NSEvent) -> Bool {
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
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
        case kVK_Tab:
            model.cycleScope(mods.contains(.shift) ? -1 : 1)
        default:
            // ⌘1–⌘6 jump to a chip. (A `where` on a multi-pattern case would only guard the last one.)
            let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6]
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
