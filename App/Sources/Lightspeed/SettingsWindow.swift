import AppKit
import LightspeedAppLogic
import Observation
import ServiceManagement
import SwiftUI

// The Settings window (menu bar item "Settings…", ⌘,). One grouped form. The settings
// themselves still live where they always have: AppTakeover (takeover.*), Dispatchers
// (dispatch.autoSend), Browser (browser.engine), SMAppService and ChromeIntegration. This model
// only mirrors them for SwiftUI and writes through.

@MainActor
@Observable
final class SettingsModel {
    enum LoginState { case off, on, needsApproval }

    /// Set by the app delegate once the takeover is running; nil on debug runs.
    @ObservationIgnored var takeover: AppTakeover? { didSet { refresh() } }
    @ObservationIgnored let onInstallChromeHelper: () -> Void

    private(set) var everywhere = false
    private(set) var appsOn: [String: Bool] = [:]
    private(set) var autoSend = Dispatchers.autoSend
    private(set) var engine = Browser.engine
    private(set) var login = LoginState.off
    /// Connected Chrome profiles; nil when the helper isn't connected.
    private(set) var chromeProfiles: Int?
    private(set) var chromeRegistrationInstalled = false

    init(onInstallChromeHelper: @escaping () -> Void) {
        self.onInstallChromeHelper = onInstallChromeHelper
        refresh()
    }

    var takeoverAvailable: Bool { takeover != nil }

    func refresh() {
        everywhere = takeover?.everywhere ?? false
        appsOn = Dictionary(uniqueKeysWithValues: TakeoverApp.all.map { ($0.bundleID, takeover?.isEnabled($0) ?? false) })
        autoSend = Dispatchers.autoSend
        engine = Browser.engine
        login = switch SMAppService.mainApp.status {
            case .enabled: .on
            case .requiresApproval: .needsApproval
            default: .off
        }
        refreshChrome()
    }

    func refreshChrome() {
        let profiles = ChromeIntegration.source.flatMap { $0.isConnected ? $0.connectedProfiles.count : nil }
        if profiles != chromeProfiles { chromeProfiles = profiles }
        let installed = ChromeIntegration.registrationInstalled
        if installed != chromeRegistrationInstalled { chromeRegistrationInstalled = installed }
    }

    // MARK: writes

    func setEverywhere(_ on: Bool) {
        takeover?.setEverywhere(on)
        refresh()
    }

    func isOn(_ app: TakeoverApp) -> Bool { everywhere || (appsOn[app.bundleID] ?? false) }

    func set(_ app: TakeoverApp, _ on: Bool) {
        takeover?.setEnabled(app, on)
        refresh()
    }

    func setAutoSend(_ on: Bool) {
        Dispatchers.autoSend = on
        Log.notice("dispatch auto-send: \(on ? "on" : "off")")
        autoSend = on
    }

    func setEngine(_ new: BrowserEngine) {
        guard BuildInfo.isDev else { return }
        Browser.engine = new
        Log.notice("browser engine: \(new.rawValue)")
        engine = Browser.engine
    }

    /// On registers the login item and, if macOS wants the user's OK, opens Login Items in
    /// System Settings. Off unregisters it.
    func setLaunchAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        do {
            if on {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } else {
                try service.unregister()
            }
            Log.notice("launch at login: \(service.status == .enabled ? "on" : "off") (status \(service.status.rawValue))")
        } catch {
            Log.error("launch at login toggle failed: \(error)")
        }
        refresh()
    }

    func removeChromeRegistration() {
        ChromeIntegration.removeRegistration()
        refreshChrome()
    }
}

/// One window, made on first use and kept. Brings itself to the front even though Lightspeed
/// is an agent app with no Dock icon.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private var window: NSWindow?

    init(onInstallChromeHelper: @escaping () -> Void) {
        model = SettingsModel(onInstallChromeHelper: onInstallChromeHelper)
    }

    func show() {
        model.refresh()
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: model))
            hosting.sizingOptions = []
            let w = SettingsWindow(contentViewController: hosting)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.title = "Lightspeed Settings"
            w.setContentSize(NSSize(width: 520, height: BuildInfo.isDev ? 720 : 660))
            w.isReleasedWhenClosed = false
            w.tabbingMode = .disallowed
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("Settings")
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    /// Back from System Settings (Login Items) or Chrome: show the current state.
    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }
}

/// ⌘W closes and ⌘, is a no-op here: an agent app has no main menu to provide them.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, mods == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": performClose(nil); return true
            case ",": return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Views

struct SettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            general
            keyboard
            takeover
            claude
            chrome
            if BuildInfo.isDev { experimental }
        }
        .formStyle(.grouped)
        .task {
            // Show the moment Chrome connects or the helper registration changes.
            while !Task.isCancelled {
                model.refreshChrome()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: sections

    private var general: some View {
        Section("General") {
            Toggle("Launch at login", isOn: Binding(get: { model.login != .off }, set: { model.setLaunchAtLogin($0) }))
            if model.login == .needsApproval {
                LabeledContent {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                } label: {
                    Text("Waiting for your OK")
                    Text("Allow Lightspeed in System Settings › General › Login Items.")
                }
            }
        }
    }

    private var keyboard: some View {
        Section("Keyboard") {
            LabeledContent {
                Keycaps(["⌘", "Space"])
            } label: {
                Text("Open Lightspeed")
                Text("Works in every app. While Spotlight has ⌘Space, use ⌥Space.")
            }
        }
    }

    private var takeover: some View {
        Section {
            ShortcutRow(keys: ["⌘", "L"], title: "Opens Lightspeed",
                        detail: "In Chrome, Lightspeed becomes the address bar for the current tab. Press ⌘L again for Chrome’s own.")
            ShortcutRow(keys: ["⌘", "T"], title: "Opens Lightspeed",
                        detail: "In Chrome, the page you pick opens in a new tab. In Claude, it starts a new Claude session.")
            ShortcutRow(keys: ["⇧", "⌘", "A"], title: "Shows the windows of the app you’re in",
                        detail: "In Chrome, it searches your open tabs. In Claude, it switches between your Claude sessions.")
            Toggle(isOn: Binding(get: { model.everywhere }, set: { model.setEverywhere($0) })) {
                Text("Use in every app")
                Text("When this is off, Lightspeed takes these shortcuts only in the apps turned on below.")
            }
            .disabled(!model.takeoverAvailable)
            ForEach(TakeoverApp.all, id: \.bundleID) { app in
                Toggle(isOn: Binding(get: { model.isOn(app) }, set: { model.set(app, $0) })) {
                    Label {
                        Text(app.name)
                    } icon: {
                        AppIcon(bundleID: app.bundleID)
                    }
                }
                .disabled(!model.takeoverAvailable || model.everywhere)
            }
        } header: {
            Text("Shortcuts in other apps")
        } footer: {
            Text("To give an app its own ⌘L, ⌘T and ⇧⌘A back, turn off “Use in every app”, then turn off that app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var claude: some View {
        Section {
            Toggle(isOn: Binding(get: { model.autoSend }, set: { model.setAutoSend($0) })) {
                Text("Send instructions automatically")
                Text("On: Lightspeed sends the instruction for you. Off: it waits in Claude until you press Return.")
            }
        } header: {
            Text("Claude")
        } footer: {
            Text("In the panel, press ⇥ on a tab, window or app to write an instruction for Claude. ↵ opens a new Claude session with it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var chrome: some View {
        Section {
            LabeledContent {
                if let n = model.chromeProfiles {
                    Label("Connected (\(n) profile\(n == 1 ? "" : "s"))", systemImage: "checkmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        Text("Not connected").foregroundStyle(.secondary)
                        Button("Add Helper…") { model.onInstallChromeHelper() }
                    }
                }
            } label: {
                Text("Chrome helper")
                Text("Shows your Chrome tabs, history and bookmarks, and switches tabs instantly.")
            }
            if model.chromeRegistrationInstalled {
                LabeledContent {
                    Button("Remove") { model.removeChromeRegistration() }
                } label: {
                    Text("Chrome helper registration")
                    Text("Deletes the one file Lightspeed adds to Chrome’s folder. Lightspeed adds it again the next time it starts.")
                }
            }
        } header: {
            Text("Chrome")
        }
    }

    private var experimental: some View {
        Section {
            Picker(selection: Binding(get: { model.engine }, set: { model.setEngine($0) })) {
                Text("Chrome").tag(BrowserEngine.chrome)
                Text("Lightspeed’s built-in browser").tag(BrowserEngine.lightspeed)
            } label: {
                Text("Open web pages in")
                Text("The built-in browser is unfinished. Expect rough edges.")
            }
        } header: {
            Text("Experimental")
        } footer: {
            Text("Developer builds only.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A taken-over shortcut: its keys, then what it does.
private struct ShortcutRow: View {
    let keys: [String]
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Keycaps(keys)
                .frame(width: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Keys drawn as small keycaps: ⌘ Space, ⇧ ⌘ A.
struct Keycaps: View {
    let keys: [String]
    init(_ keys: [String]) { self.keys = keys }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, key.count > 1 ? 6 : 0)
                    .frame(minWidth: 21, minHeight: 20)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quaternary))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys.joined(separator: " "))
    }
}

/// The app's own icon, small, or a plain app symbol when it isn't installed.
private struct AppIcon: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "app")
        }
    }
}
