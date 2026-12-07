import AppKit
import LightspeedAppLogic

/// The menu bar item. Short on purpose: the options live in the Settings window.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// Shown only while Accessibility, the one permission Lightspeed needs, is missing.
    private let grantItem = NSMenuItem(title: "Grant Permissions…", action: #selector(grantPermissions), keyEquivalent: "")
    private let chromeItem = NSMenuItem(title: "Chrome", action: nil, keyEquivalent: "")
    private let onShow: () -> Void
    private let onSettings: () -> Void
    private let onGrantPermissions: () -> Void
    private let onInstallChromeHelper: () -> Void

    init(onShow: @escaping () -> Void, onSettings: @escaping () -> Void, onGrantPermissions: @escaping () -> Void,
         onInstallChromeHelper: @escaping () -> Void) {
        self.onShow = onShow
        self.onSettings = onSettings
        self.onGrantPermissions = onGrantPermissions
        self.onInstallChromeHelper = onInstallChromeHelper
        super.init()
        if let button = item.button {
            // The aleph template image (falls back to a bolt in builds without it).
            let image = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Lightspeed")
            image?.isTemplate = true
            image?.size = NSSize(width: 18, height: 18)
            image?.accessibilityDescription = "Lightspeed"
            button.image = image
        }
        let menu = NSMenu()
        menu.delegate = self
        let show = NSMenuItem(title: "Show Lightspeed", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        grantItem.target = self
        chromeItem.target = self
        let update = NSMenuItem(title: "Check for Updates…", action: #selector(Updater.checkForUpdates(_:)), keyEquivalent: "")
        update.target = Updater.shared
        update.isHidden = !Updater.shared.isEnabled
        let quit = NSMenuItem(title: "Quit Lightspeed", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.items = [show, settings, grantItem, .separator(), chromeItem, .separator(), update, quit]
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        grantItem.isHidden = Permissions.accessibility == .granted
        if let chrome = ChromeIntegration.source, chrome.isConnected {
            let n = chrome.connectedProfiles.count
            chromeItem.title = "Chrome: connected (\(n) profile\(n == 1 ? "" : "s"))"
            chromeItem.action = nil
        } else {
            chromeItem.title = "Chrome: not connected — Add Helper…"
            chromeItem.action = #selector(installChromeHelper)
        }
    }

    // Each action waits for the menu to finish tracking before a window or the panel takes key.

    @objc private func showPanel() { DispatchQueue.main.async { [onShow] in onShow() } }

    @objc private func openSettings() { DispatchQueue.main.async { [onSettings] in onSettings() } }

    @objc private func grantPermissions() { DispatchQueue.main.async { [onGrantPermissions] in onGrantPermissions() } }

    @objc private func installChromeHelper() { DispatchQueue.main.async { [onInstallChromeHelper] in onInstallChromeHelper() } }

    @objc private func quit() { NSApp.terminate(nil) }
}
