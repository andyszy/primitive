import AppKit
import LightspeedAppLogic
import ServiceManagement

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let chromeItem = NSMenuItem(title: "Chrome", action: nil, keyEquivalent: "")
    private let removeChromeItem = NSMenuItem(title: "Remove Chrome Helper Registration", action: #selector(removeChromeRegistration), keyEquivalent: "")
    private let takeoverItems: [(TakeoverApp, NSMenuItem)] = TakeoverApp.all.map {
        ($0, NSMenuItem(title: $0.menuTitle, action: #selector(toggleTakeover(_:)), keyEquivalent: ""))
    }
    private let everywhereItem = NSMenuItem(title: TakeoverApp.everywhereTitle, action: #selector(toggleEverywhere), keyEquivalent: "")
    private let autoSendItem = NSMenuItem(title: "Send Instructions in Claude Automatically", action: #selector(toggleAutoSend), keyEquivalent: "")
    /// "Open Web Pages In ▸ Chrome / Lightspeed" (`browser.engine`, radio).
    private let engineItem = NSMenuItem(title: "Open Web Pages In", action: nil, keyEquivalent: "")
    private lazy var engineChoices: [(BrowserEngine, NSMenuItem)] = BrowserEngine.allCases.map { engine in
        let item = NSMenuItem(title: engine == .chrome ? "Chrome" : "Lightspeed", action: #selector(chooseEngine(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = engine.rawValue
        return (engine, item)
    }
    /// Set by the app delegate once the takeover is running.
    var takeover: AppTakeover?
    private let onShow: () -> Void
    private let onGrantPermissions: () -> Void
    private let onInstallChromeHelper: () -> Void

    init(onShow: @escaping () -> Void, onGrantPermissions: @escaping () -> Void, onInstallChromeHelper: @escaping () -> Void) {
        self.onShow = onShow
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
        loginItem.target = self
        let grant = NSMenuItem(title: "Grant Permissions…", action: #selector(grantPermissions), keyEquivalent: "")
        grant.target = self
        let quit = NSMenuItem(title: "Quit Lightspeed", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        let update = NSMenuItem(title: "Check for Updates…", action: #selector(Updater.checkForUpdates(_:)), keyEquivalent: "")
        update.target = Updater.shared
        update.isHidden = !Updater.shared.isEnabled
        chromeItem.target = self
        removeChromeItem.target = self
        for (_, item) in takeoverItems { item.target = self; item.indentationLevel = 1 }
        everywhereItem.target = self
        autoSendItem.target = self
        let engineMenu = NSMenu()
        engineMenu.items = engineChoices.map(\.1)
        engineItem.submenu = engineMenu
        menu.items = [show, grant, loginItem, .separator()] + [everywhereItem] + takeoverItems.map(\.1) + [autoSendItem, engineItem]
            + [.separator(), chromeItem, removeChromeItem, .separator(), update, quit]
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let everywhere = takeover?.everywhere ?? false
        everywhereItem.state = everywhere ? .on : .off
        everywhereItem.isEnabled = takeover != nil
        // With every app on, the per-app switches are moot: shown on and greyed out.
        for (app, item) in takeoverItems {
            item.state = everywhere || (takeover?.isEnabled(app) ?? false) ? .on : .off
            item.isEnabled = takeover != nil && !everywhere
        }
        autoSendItem.state = Dispatchers.autoSend ? .on : .off
        let engine = Browser.engine
        for (e, item) in engineChoices { item.state = e == engine ? .on : .off }
        if let chrome = ChromeIntegration.source, chrome.isConnected {
            let n = chrome.connectedProfiles.count
            chromeItem.title = "Chrome: connected (\(n) profile\(n == 1 ? "" : "s"))"
            chromeItem.action = nil
        } else {
            chromeItem.title = "Chrome: not connected — Add Helper…"
            chromeItem.action = #selector(installChromeHelper)
        }
        removeChromeItem.isHidden = !ChromeIntegration.registrationInstalled
        switch SMAppService.mainApp.status {
        case .enabled: loginItem.state = .on
        case .requiresApproval: loginItem.state = .mixed
        default: loginItem.state = .off
        }
    }

    @objc private func showPanel() {
        // Let the menu finish tracking before the panel takes key.
        DispatchQueue.main.async { [onShow] in onShow() }
    }

    @objc private func grantPermissions() {
        DispatchQueue.main.async { [onGrantPermissions] in onGrantPermissions() }
    }

    @objc private func toggleTakeover(_ sender: NSMenuItem) {
        guard let takeover, let app = takeoverItems.first(where: { $0.1 === sender })?.0 else { return }
        takeover.setEnabled(app, !takeover.isEnabled(app))
    }

    @objc private func toggleEverywhere() {
        guard let takeover else { return }
        takeover.setEverywhere(!takeover.everywhere)
    }

    @objc private func toggleAutoSend() {
        Dispatchers.autoSend.toggle()
        Log.notice("dispatch auto-send: \(Dispatchers.autoSend ? "on" : "off")")
    }

    @objc private func chooseEngine(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let engine = BrowserEngine(rawValue: raw) else { return }
        Browser.engine = engine
        Log.notice("browser engine: \(engine.rawValue)")
    }

    @objc private func installChromeHelper() {
        DispatchQueue.main.async { [onInstallChromeHelper] in onInstallChromeHelper() }
    }

    @objc private func removeChromeRegistration() { ChromeIntegration.removeRegistration() }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
            Log.notice("launch at login: \(service.status == .enabled ? "on" : "off") (status \(service.status.rawValue))")
        } catch {
            Log.error("launch at login toggle failed: \(error)")
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
