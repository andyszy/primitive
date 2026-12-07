import AppKit
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import Observation

@MainActor
@Observable
final class LauncherViewModel {
    private(set) var query = ""
    private(set) var scope: Scope = .all
    private(set) var mode: SummonMode = .global
    private(set) var rows: [ResultRow] = []
    private(set) var counts: [Scope: Int] = [:]
    var selectedIndex = 0

    /// Set when ⌘Space could not be used and Lightspeed fell back to another combo.
    var hotkeyFallback: KeyCombo?
    var accessibilityNeeded = false
    private(set) var waitingCount = 0

    @ObservationIgnored private let registry: SourceRegistry
    @ObservationIgnored var requestHide: () -> Void = {}
    @ObservationIgnored var contentHeightChanged: (CGFloat) -> Void = { _ in }

    init(registry: SourceRegistry) {
        self.registry = registry
    }

    var selectedRow: ResultRow? { rows.indices.contains(selectedIndex) ? rows[selectedIndex] : nil }

    var sectionTitle: String? {
        guard query.isEmpty, !mode.isAddressBar else { return nil }
        return scope == .all ? "Recent" : scope.title
    }

    // MARK: search

    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        refresh(keepSelection: false)
    }

    /// A new snapshot was swapped in: re-run the search, keep the selected row if it survives.
    func catalogChanged() {
        waitingCount = registry.waitingCount
        refresh(keepSelection: true)
    }

    /// Runs the engine synchronously so results never lag the text.
    func refresh(keepSelection: Bool) {
        let previous = keepSelection ? selectedRow?.id : nil
        var result = search(Query(text: query, scope: scope, mode: mode, now: Date()), in: registry.snapshot)
        if query.trimmingCharacters(in: .whitespaces).isEmpty, scope == .all {
            result = RecentsDedupe.apply(result, hasTabs: registry.hasTabs, hasSessions: registry.hasSessions)
        }
        rows = result.rows
        counts = result.counts
        if let previous, let i = rows.firstIndex(where: { $0.id == previous }) {
            selectedIndex = i
        } else {
            selectedIndex = rows.isEmpty ? 0 : min(max(result.selectedIndex, 0), rows.count - 1)
        }
    }

    // MARK: show / hide

    func prepareForShow(mode: SummonMode, prefill: String? = nil) {
        self.mode = mode
        scope = .all
        if let prefill { query = prefill }
        accessibilityNeeded = !AXIsProcessTrusted() || (Composition.windowsSource?.needsAccessibility ?? false)
        waitingCount = registry.waitingCount
        refresh(keepSelection: false)
    }

    // MARK: keyboard

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + rows.count) % rows.count
    }

    func setScope(_ s: Scope) {
        guard s != scope else { return }
        scope = s
        refresh(keepSelection: false)
    }

    /// ⇥ / ⇧⇥: step through the chips, skipping dimmed ones while typing.
    func cycleScope(_ direction: Int) {
        let all = Scope.allCases
        var i = all.firstIndex(of: scope) ?? 0
        for _ in all.indices {
            i = (i + direction + all.count) % all.count
            let s = all[i]
            if s == .all || query.isEmpty || (counts[s] ?? 0) > 0 {
                setScope(s)
                return
            }
        }
    }

    /// Esc: clear text, then reset scope, then hide.
    func escape() {
        if !query.isEmpty {
            query = ""
            refresh(keepSelection: false)
        } else if scope != .all {
            setScope(.all)
        } else {
            requestHide()
        }
    }

    func activateSelected(_ key: ActKey) {
        guard let row = selectedRow else { return }
        activate(row, key: key)
    }

    func click(_ index: Int, key: ActKey) {
        guard rows.indices.contains(index) else { return }
        selectedIndex = index
        activate(rows[index], key: key)
    }

    private func activate(_ row: ResultRow, key: ActKey) {
        let item = row.item
        let plan = ActionPlanner.plan(verb: row.verb, item: item, key: key, supported: registry.supportedActions(for: item))
        guard plan != .none else {
            NSSound.beep()
            return
        }
        // Hide first, then hand activation to the target app (macOS cooperative activation:
        // only the app that has it can give it away, so yield before the source activates).
        requestHide()
        yieldActivation(toAppFor: item, plan: plan)
        Log.notice("act: \(key) \(row.verb) -> \(plan) on \(item.id.source.rawValue)")
        switch plan {
        case .perform(let action):
            Task {
                do { try await registry.perform(action, on: item) } catch {
                    Log.error("perform \(action.rawValue) on \(item.id) failed: \(error)")
                }
            }
        case .openURL(let url):
            if !(item.kind == .web && item.id.source == .web) { registry.bump(item.id) }
            NSWorkspace.shared.open(url)
        case .none:
            break
        }
    }

    private func yieldActivation(toAppFor item: Item, plan: ActionPlan) {
        let bundleID: String? =
            switch plan {
            case .openURL(let url):
                NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
            default:
                item.bundleID
                    ?? (item.kind == .session ? RecentsDedupe.claudeBundleID : nil)
                    ?? (item.kind == .tab || item.kind == .history || item.kind == .bookmark ? RecentsDedupe.chromeBundleID : nil)
                    ?? windowOwnerBundleID(item)
            }
        guard let bundleID else { return }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            NSApp.yieldActivation(to: app)
        } else {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: bundleID)
        }
    }

    /// Window keys are "pid:windowID".
    private func windowOwnerBundleID(_ item: Item) -> String? {
        guard item.kind == .window, let pid = item.id.key.split(separator: ":").first.flatMap({ Int32($0) }) else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    // MARK: labels

    func verbLabel(_ row: ResultRow) -> String { ActionPlanner.label(row.verb) }

    func alternateLabel(_ row: ResultRow) -> String {
        let supported = registry.supportedActions(for: row.item)
        if supported.contains(.openStandalone) { return "New Window" }
        let alt = ActionPlanner.alternate(of: row.verb)
        return alt == row.verb ? ActionPlanner.label(row.verb) : ActionPlanner.label(alt)
    }

    func canReveal(_ row: ResultRow) -> Bool {
        registry.supportedActions(for: row.item).contains(.revealInNativeNav)
    }

    // MARK: notices

    func requestAccessibility() {
        Permissions.requestAccessibility()
        Task { @MainActor in
            for _ in 0..<120 {
                try? await Task.sleep(for: .seconds(1))
                if AXIsProcessTrusted() {
                    accessibilityNeeded = false
                    Log.notice("permissions: accessibility granted")
                    return
                }
            }
        }
    }

    func openKeyboardShortcutsSettings() {
        requestHide()
        NSWorkspace.shared.open(SpotlightShortcut.settingsURL)
    }
}
