import AppKit
import Carbon.HIToolbox
import LightspeedAppLogic
import LightspeedEngine

struct KeyCombo: Hashable, CustomStringConvertible {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let display: String
    var description: String { display }

    static let commandSpace = KeyCombo(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(cmdKey), display: "⌘Space")
    static let optionSpace = KeyCombo(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey), display: "⌥Space")
    static let commandL = KeyCombo(keyCode: UInt32(kVK_ANSI_L), carbonModifiers: UInt32(cmdKey), display: "⌘L")
    static let commandT = KeyCombo(keyCode: UInt32(kVK_ANSI_T), carbonModifiers: UInt32(cmdKey), display: "⌘T")
    static let commandShiftA = KeyCombo(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(cmdKey | shiftKey), display: "⇧⌘A")
}

/// Carbon RegisterEventHotKey wrapper. One application event handler dispatches by hotkey id.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlerRef: EventHandlerRef?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private static let signature = OSType(0x4C53_5044)  // 'LSPD'

    /// Returns the hotkey id, or the OSStatus from RegisterEventHotKey on failure.
    func register(_ combo: KeyCombo, action: @escaping () -> Void) -> Result<UInt32, HotKeyError> {
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return .failure(HotKeyError(status: status)) }
        refs[id] = ref
        actions[id] = action
        return .success(id)
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }

    fileprivate func fire(_ id: UInt32) { actions[id]?() }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var hk = EventHotKeyID()
                let err = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &hk)
                guard err == noErr else { return err }
                let id = hk.id
                // Carbon delivers application-target events on the main thread.
                MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
                return noErr
            }, 1, &spec, nil, &handlerRef)
        if status != noErr { Log.error("InstallEventHandler failed: \(status)") }
    }
}

struct HotKeyError: Error, CustomStringConvertible {
    let status: OSStatus
    var description: String {
        status == OSStatus(eventHotKeyExistsErr) ? "already registered (\(status))" : "OSStatus \(status)"
    }
}

/// Reads (never writes) the Spotlight "Show Spotlight search" symbolic hotkey (id 64).
enum SpotlightShortcut {
    /// True when Spotlight's shortcut is enabled and bound to ⌘Space, including the default
    /// case where the user never touched it (no entry in the plist).
    static func ownsCommandSpace() -> Bool {
        // Re-read from disk: the user may have changed it in System Settings since launch.
        CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
        guard
            let all = CFPreferencesCopyAppValue(
                "AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any],
            let entry = all["64"] as? [String: Any]
        else { return true }
        let enabled = (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? Int) == 1)
        guard enabled else { return false }
        guard let value = entry["value"] as? [String: Any], let params = value["parameters"] as? [Int], params.count >= 3
        else { return true }
        return params[1] == kVK_Space && params[2] == 1_048_576  // NSEvent.ModifierFlags.command
    }

    /// Keyboard > Keyboard Shortcuts in System Settings. Opened only when the user clicks.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts")!
}

/// What a taken-over ⌘L / ⌘T asks for.
enum TakeoverRequest {
    case chromeAddressBar, chromeNewTab, chromeTabs, claudeSwitch, claudeNewSession, global, thisApp
}

/// ⌘L / ⌘T while a listed app is frontmost (TakeoverApp.all), each behind its own switch
/// (`takeover.<bundle id>`: Chrome off by default; Claude, Finder, Terminal on). The two hotkeys are registered
/// only while such an app is frontmost and released as soon as it isn't.
@MainActor
final class AppTakeover {
    private let summon: (TakeoverRequest) -> Void
    private var ids: [UInt32] = []
    private var commandLID: UInt32?
    private var activeApp: TakeoverApp?
    private var observer: NSObjectProtocol?

    init(summon: @escaping (TakeoverRequest) -> Void) {
        self.summon = summon
        var defaults: [String: Any] = [:]
        for app in TakeoverApp.all { defaults[app.defaultsKey] = app.defaultOn }
        // The earlier single switch for Chrome still counts if it was turned on.
        if UserDefaults.standard.bool(forKey: "chromeTakeover") { defaults[TakeoverApp.chrome.defaultsKey] = true }
        defaults[TakeoverApp.everywhereKey] = true
        UserDefaults.standard.register(defaults: defaults)
    }

    var everywhere: Bool { UserDefaults.standard.bool(forKey: TakeoverApp.everywhereKey) }

    func setEverywhere(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: TakeoverApp.everywhereKey)
        Log.notice("takeover: every app \(on ? "on" : "off")")
        evaluate(NSWorkspace.shared.frontmostApplication)
    }

    func isEnabled(_ app: TakeoverApp) -> Bool { UserDefaults.standard.bool(forKey: app.defaultsKey) }

    func setEnabled(_ app: TakeoverApp, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: app.defaultsKey)
        Log.notice("takeover: \(app.name) \(on ? "on" : "off")")
        evaluate(NSWorkspace.shared.frontmostApplication)
    }

    func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.evaluate(app) }
        }
        evaluate(NSWorkspace.shared.frontmostApplication)
        Log.notice("takeover: every app \(everywhere ? "on" : "off"); " + TakeoverApp.all.map { "\($0.name) \(isEnabled($0) ? "on" : "off")" }.joined(separator: ", "))
    }

    private func requests(for app: TakeoverApp) -> [(KeyCombo, TakeoverRequest)] {
        switch app.kind {
        case .chrome: [(.commandL, .chromeAddressBar), (.commandT, .chromeNewTab), (.commandShiftA, .chromeTabs)]
        case .claude: [(.commandL, .global), (.commandT, .claudeNewSession), (.commandShiftA, .claudeSwitch)]
        case .plain: [(.commandL, .global), (.commandT, .global), (.commandShiftA, .thisApp)]
        }
    }

    private func evaluate(_ frontmost: NSRunningApplication?) {
        let want = TakeoverApp.resolve(
            bundleID: frontmost?.bundleIdentifier, name: frontmost?.localizedName, everywhere: everywhere,
            isEnabled: { self.isEnabled($0) })
        guard want != activeApp else { return }
        release()
        guard let app = want else { return }
        for (combo, request) in requests(for: app) {
            switch HotKeyCenter.shared.register(combo, action: { [weak self] in self?.summon(request) }) {
            case .success(let id):
                ids.append(id)
                if combo == .commandL { commandLID = id }
            case .failure(let e): Log.error("takeover: \(combo) in \(app.name) failed: \(e)")
            }
        }
        activeApp = app
        Log.notice("takeover: \(requests(for: app).map(\.0.display).joined(separator: "/")) registered (\(app.name) frontmost)")
    }

    private func release() {
        guard !ids.isEmpty || activeApp != nil else { return }
        ids.forEach { HotKeyCenter.shared.unregister($0) }
        ids.removeAll()
        commandLID = nil
        if let app = activeApp { Log.notice("takeover: ⌘L/⌘T released (\(app.name))") }
        activeApp = nil
    }

    /// ⌘L pressed while Lightspeed is already open from ⌘L in Chrome: let Chrome have it.
    /// Releases our ⌘L, posts ONE synthetic ⌘L to Chrome's process (the only synthetic input in
    /// the app), then takes ⌘L back after ~150 ms. Never used for Claude.
    func passThroughCommandL() {
        guard activeApp == .chrome,
            let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: TakeoverApp.chrome.bundleID).first
        else { return }
        if let id = commandLID {
            HotKeyCenter.shared.unregister(id)
            ids.removeAll { $0 == id }
            commandLID = nil
        }
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_L), keyDown: down)
            e?.flags = .maskCommand
            e?.postToPid(chrome.processIdentifier)
        }
        Log.notice("takeover: ⌘L passed through to Chrome")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.activeApp == .chrome, self.commandLID == nil else { return }
                if case .success(let id) = HotKeyCenter.shared.register(.commandL, action: { [weak self] in
                    self?.summon(.chromeAddressBar)
                }) {
                    self.ids.append(id)
                    self.commandLID = id
                }
            }
        }
    }
}
