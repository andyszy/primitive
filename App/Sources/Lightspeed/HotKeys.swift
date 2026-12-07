import AppKit
import Carbon.HIToolbox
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

/// ⌘L / ⌘T while Google Chrome is frontmost, behind the `chromeTakeover` default (off by default).
@MainActor
final class ChromeTakeover {
    static let defaultsKey = "chromeTakeover"
    static let chromeBundleID = "com.google.Chrome"

    private let summon: (SummonMode) -> Void
    private var ids: [UInt32] = []
    private var observer: NSObjectProtocol?

    init(summon: @escaping (SummonMode) -> Void) {
        self.summon = summon
        UserDefaults.standard.register(defaults: [Self.defaultsKey: false])
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.defaultsKey) }

    func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.evaluate(frontmostBundleID: bid) }
        }
        evaluate(frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        Log.notice("chrome takeover: \(isEnabled ? "enabled" : "disabled (defaults write dev.lightspeed.app chromeTakeover -bool true)")")
    }

    private func evaluate(frontmostBundleID: String?) {
        let want = isEnabled && frontmostBundleID == Self.chromeBundleID
        if want, ids.isEmpty {
            for (combo, mode) in [(KeyCombo.commandL, SummonMode.chromeAddressBar(currentURL: nil)), (.commandT, .chromeNewTab)] {
                switch HotKeyCenter.shared.register(combo, action: { [weak self] in self?.summon(mode) }) {
                case .success(let id): ids.append(id)
                case .failure(let e): Log.error("chrome takeover: \(combo) failed: \(e)")
                }
            }
            Log.notice("chrome takeover: ⌘L/⌘T registered (Chrome frontmost)")
        } else if !want, !ids.isEmpty {
            ids.forEach { HotKeyCenter.shared.unregister($0) }
            ids.removeAll()
            Log.notice("chrome takeover: ⌘L/⌘T released")
        }
    }
}
