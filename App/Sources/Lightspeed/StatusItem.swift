import AppKit
import ServiceManagement

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let onShow: () -> Void

    init(onShow: @escaping () -> Void) {
        self.onShow = onShow
        super.init()
        if let button = item.button {
            let image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Lightspeed")
            image?.isTemplate = true
            button.image = image
        }
        let menu = NSMenu()
        menu.delegate = self
        let show = NSMenuItem(title: "Show Lightspeed", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        loginItem.target = self
        let quit = NSMenuItem(title: "Quit Lightspeed", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.items = [show, loginItem, .separator(), quit]
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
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
