import AppKit
import ApplicationServices
import CoreGraphics

/// Reports permission status without prompting. The only prompt it can trigger is
/// Accessibility, and only from `requestAccessibility()` after a user click.
/// Screen Recording and Input Monitoring are never requested.
enum Permissions {
    enum State: String {
        case granted, denied, notDetermined = "not determined", unknown
    }

    static var accessibility: State { AXIsProcessTrusted() ? .granted : .denied }

    /// CGPreflightScreenCaptureAccess does not prompt.
    static var screenRecording: State { CGPreflightScreenCaptureAccess() ? .granted : .denied }

    /// Apple Events to `bundleID`, without asking. Blocks briefly; call off the main thread.
    static func automation(bundleID: String) -> State {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .unknown }
        let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        default: return .unknown  // procNotFound (-600) when the target is not running
        }
    }

    /// Accessibility > Privacy & Security in System Settings.
    static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    private static let accessibilityPromptedKey = "permissions.accessibilityPrompted"

    /// Call only from a user click. The first time, shows the system prompt (it adds Lightspeed
    /// to the Accessibility list and offers to open Settings). macOS shows that prompt only once,
    /// so later clicks open the Accessibility pane directly.
    static func requestAccessibility() {
        guard !AXIsProcessTrusted() else { return }
        if UserDefaults.standard.bool(forKey: accessibilityPromptedKey) {
            NSWorkspace.shared.open(accessibilitySettingsURL)
            return
        }
        UserDefaults.standard.set(true, forKey: accessibilityPromptedKey)
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func logStatus() {
        Log.notice("permissions: accessibility=\(accessibility.rawValue) screenRecording=\(screenRecording.rawValue)")
        Task.detached(priority: .utility) {
            let chrome = automation(bundleID: "com.google.Chrome")
            Log.notice("permissions: automation(Chrome)=\(chrome.rawValue)")
        }
    }
}
