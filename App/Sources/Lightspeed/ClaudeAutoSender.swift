import AppKit
import ApplicationServices
import Foundation
import LightspeedAppLogic

/// Sends a dispatched prompt that's already in Claude's composer.
protocol ClaudeAutoSending: Sendable {
    /// `returnTo`: the app that was frontmost before the dispatch, to get focus back afterwards.
    @MainActor func send(prompt: String, returnTo: pid_t?) async
}

/// Presses Return once in the Claude app, and nothing else, after checking that Claude is
/// frontmost and that its focused element is the composer holding our prompt. If a check
/// still fails after `timeout`, it presses nothing and leaves Claude in front with the text.
///
/// The one other press: if Claude asks "Add this text to a new message?" about link-supplied
/// text, its "Add text" button is pressed through Accessibility, since sending needs it.
struct ClaudeAutoSender: ClaudeAutoSending {
    static let bundleID = "com.anthropic.claudefordesktop"
    var timeout: Duration = .seconds(3)

    @MainActor func send(prompt: String, returnTo: pid_t?) async {
        let start = ContinuousClock.now
        func ms() -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }

        var reason = "Claude isn't running"
        var pressedAddText = false
        var ready: (pid: pid_t, app: AXUIElement)?
        var claudeFrontAt: ContinuousClock.Instant?
        var primed = Set<pid_t>()

        while ContinuousClock.now - start < timeout {
            if let claude = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first {
                let pid = claude.processIdentifier
                let ax = AXUIElementCreateApplication(pid)
                if !primed.contains(pid) {
                    // Electron builds its accessibility tree only when asked.
                    AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                    primed.insert(pid)
                }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                    reason = "Claude isn't frontmost"
                } else {
                    if claudeFrontAt == nil { claudeFrontAt = .now }
                    let composer = Self.focusedText(ax)
                    if let composer, ComposerMatch.matches(composer: composer, prompt: prompt) {
                        ready = (pid, ax)
                        break
                    }
                    if !pressedAddText, Self.pressAddTextIfAsked(ax) {
                        pressedAddText = true
                        Log.notice("auto-send: pressed Claude's \"Add text\" for the link text")
                    }
                    reason = composer == nil ? "Claude's focused element isn't a text field"
                        : "Claude's composer doesn't hold the prompt"
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        guard let (pid, ax) = ready else {
            Log.notice("auto-send: not sent after \(ms()) ms: \(reason). Left the text in Claude.")
            return
        }
        let readyMs = ms()
        Self.pressReturn(pid: pid)

        // Claude clears the composer once the message goes.
        var sent = false
        let sentDeadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < sentDeadline {
            try? await Task.sleep(for: .milliseconds(100))
            let text = Self.focusedText(ax) ?? ""
            if !ComposerMatch.matches(composer: text, prompt: prompt) { sent = true; break }
        }

        var focusBack = false
        if let returnTo, returnTo != pid, let app = NSRunningApplication(processIdentifier: returnTo), !app.isTerminated {
            NSApp.yieldActivation(to: app)
            app.activate()
            let deadline = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < deadline {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == returnTo { focusBack = true; break }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        let front = claudeFrontAt.map { Int((ContinuousClock.now - $0) / .milliseconds(1)) } ?? -1
        Log.notice("auto-send: sent=\(sent) readyAfter=\(readyMs) ms claudeInFront=\(front) ms total=\(ms()) ms focusBack=\(focusBack)\(pressedAddText ? " addText=pressed" : "")")
    }

    /// One Return (down and up), posted to Claude's process only.
    @MainActor static func pressReturn(pid: pid_t) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: down) else { continue }
            e.flags = []
            e.postToPid(pid)
        }
    }

    static func attribute(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    /// The focused element's text, if it's a text field.
    static func focusedText(_ app: AXUIElement) -> String? {
        guard let f = attribute(app, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        let el = f as! AXUIElement
        let role = attribute(el, kAXRoleAttribute) as? String
        guard role == kAXTextAreaRole || role == kAXTextFieldRole || role == "AXComboBox" else { return nil }
        return attribute(el, kAXValueAttribute) as? String
    }

    /// Presses "Add text" only inside Claude's "Add this text to a new message?" dialog.
    static func pressAddTextIfAsked(_ app: AXUIElement) -> Bool {
        guard let w = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() else { return false }
        var queue = [w as! AXUIElement]
        var seen = 0
        var sawQuestion = false
        var button: AXUIElement?
        while !queue.isEmpty, seen < 4000 {
            let el = queue.removeFirst()
            seen += 1
            let role = attribute(el, kAXRoleAttribute) as? String
            let texts = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { attribute(el, $0) as? String }
            if texts.contains(where: { $0.contains("Add this text to a new message?") }) { sawQuestion = true }
            if role == kAXButtonRole, texts.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "Add text" }) { button = el }
            if sawQuestion, button != nil { break }
            if let kids = attribute(el, kAXChildrenAttribute) as? [AXUIElement] { queue += kids }
        }
        guard sawQuestion, let button else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
}
