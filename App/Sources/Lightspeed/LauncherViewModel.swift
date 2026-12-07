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
    /// App-level preset on top of the engine (⌘L / ⌘T in Claude).
    private(set) var preset: PanelPreset = .none
    private(set) var rows: [ResultRow] = []
    private(set) var counts: [Scope: Int] = [:]
    var selectedIndex = 0 { didSet { if oldValue != selectedIndex { layoutChanged() } } }
    /// Recents beyond the first `recentsLimit` ("N more — type to search").
    private(set) var moreCount = 0
    /// Set by the panel controller from the current screen (60% of its visible height).
    var maxPanelHeight: CGFloat = 600
    static let recentsLimit = 9

    /// Set when ⌘Space could not be used and Lightspeed fell back to another combo.
    var hotkeyFallback: KeyCombo? { didSet { layoutChanged() } }
    var accessibilityNeeded = false { didSet { if oldValue != accessibilityNeeded { layoutChanged() } } }
    private(set) var waitingCount = 0

    @ObservationIgnored private let registry: SourceRegistry
    @ObservationIgnored var requestHide: () -> Void = {}
    /// Called whenever `panelHeight` may have changed, so the controller can resize the panel.
    @ObservationIgnored var layoutChanged: () -> Void = {}
    /// The MRU the panel should present with ("where you are now" first). Set by the
    /// controller on show; nil means use the registry's snapshot as is.
    @ObservationIgnored var presentationSnapshot: Snapshot?
    /// What SwiftUI actually laid out (hosting-view coordinates, top-left origin), for the self-test.
    @ObservationIgnored var measuredContentHeight: CGFloat = 0
    @ObservationIgnored var measuredFooterFrame: CGRect = .zero

    init(registry: SourceRegistry) {
        self.registry = registry
    }

    var selectedRow: ResultRow? { rows.indices.contains(selectedIndex) ? rows[selectedIndex] : nil }

    var sectionTitle: String? {
        guard query.isEmpty, !mode.isAddressBar, !preset.isNewSession else { return nil }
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
        // Re-derive "where you are now" on the new snapshot rather than dropping it: a rebuild
        // landing just after a show (e.g. from the last switch's MRU bump) must not undo it.
        presentationSnapshot = preset == .claudeSwitch ? registry.claudeSwitchSnapshot() : registry.presentationSnapshot()
        waitingCount = registry.waitingCount
        refresh(keepSelection: true)
    }

    /// Runs the engine synchronously so results never lag the text.
    func refresh(keepSelection: Bool) {
        let previous = keepSelection ? selectedRow?.id : nil
        let empty = query.trimmingCharacters(in: .whitespaces).isEmpty
        let snapshot = presentationSnapshot ?? registry.snapshot
        var result = search(
            Query(text: query, scope: scope, mode: mode, now: Date(), maxRows: empty ? 1000 : Query.defaultMaxRows),
            in: snapshot)
        if empty, scope == .all, !preset.isNewSession {
            result = RecentsDedupe.apply(result, hasTabs: registry.hasTabs, hasSessions: registry.hasSessions)
        }
        if case .claudeNewSession(let folder) = preset, scope == .all {
            result = ClaudeModes.newSessionResults(result, text: query, folder: folder)
        }
        // Empty query: show the first few in the engine's order, and say how many more there are.
        if empty, !preset.isNewSession, result.rows.count > Self.recentsLimit {
            moreCount = result.rows.count - Self.recentsLimit
            result.rows = Array(result.rows.prefix(Self.recentsLimit))
        } else {
            moreCount = 0
        }
        rows = result.rows
        counts = result.counts
        if let previous, let i = rows.firstIndex(where: { $0.id == previous }) {
            selectedIndex = i
        } else {
            selectedIndex = rows.isEmpty ? 0 : min(max(result.selectedIndex, 0), rows.count - 1)
        }
        layoutChanged()
    }

    // MARK: layout (deterministic, so the panel is sized before it is ordered front)

    enum Metrics {
        static let field: CGFloat = 58
        static let chips: CGFloat = 32
        static let separator: CGFloat = 1
        /// One compact line (28) plus 8 of padding under it: the footer is the last thing.
        static let footerLine: CGFloat = 28
        static let footerBottomPadding: CGFloat = 8
        static let footer: CGFloat = footerLine + footerBottomPadding
        static let notice: CGFloat = 34
        static let listPadding: CGFloat = 12
        static let section: CGFloat = 26
        static let row: CGFloat = 40
        static let tallRow: CGFloat = 54
        static let more: CGFloat = 28
        static let empty: CGFloat = 60
    }

    /// The selected session or tab row grows one line to show its detail.
    static func showsDetail(_ item: Item, selected: Bool) -> Bool {
        selected && (item.kind == .session || item.kind == .tab) && !(item.detail ?? "").isEmpty
    }

    var noticeCount: Int { (hotkeyFallback != nil ? 1 : 0) + (accessibilityNeeded ? 1 : 0) }

    var chromeHeight: CGFloat {
        Metrics.field + Metrics.chips + Metrics.separator + Metrics.footer + CGFloat(noticeCount) * Metrics.notice
    }

    var listContentHeight: CGFloat {
        var h = Metrics.listPadding + (sectionTitle != nil ? Metrics.section : 0)
        if rows.isEmpty { h += Metrics.empty }
        for (i, r) in rows.enumerated() {
            h += Self.showsDetail(r.item, selected: i == selectedIndex) ? Metrics.tallRow : Metrics.row
        }
        if moreCount > 0 { h += Metrics.more }
        return h
    }

    var listHeight: CGFloat { max(0, min(listContentHeight, maxPanelHeight - chromeHeight)) }
    var panelHeight: CGFloat { chromeHeight + listHeight }

    // MARK: show / hide

    func prepareForShow(mode: SummonMode, prefill: String? = nil, snapshot: Snapshot? = nil, preset: PanelPreset = .none) {
        presentationSnapshot = snapshot
        self.mode = mode
        self.preset = preset
        scope = preset == .claudeSwitch ? .claude : .all
        // Every summon starts fresh (or from the prefill), so ⌘Space ↵ always flips back.
        query = prefill ?? ""
        let needsAX = !AXIsProcessTrusted() || (Composition.windowsSource?.needsAccessibility ?? false)
        if accessibilityNeeded != needsAX { accessibilityNeeded = needsAX }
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
        registry.noteLeavingCurrent()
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
            ChromeIntegration.open(url, verb: row.verb, key: key, mode: mode)
        case .none:
            break
        }
    }

    private func yieldActivation(toAppFor item: Item, plan: ActionPlan) {
        let bundleID: String? =
            switch plan {
            case .openURL(let url):
                ChromeIntegration.routesToChrome(url, mode: mode)
                    ? ChromeIntegration.bundleID
                    : NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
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

    func verbLabel(_ row: ResultRow) -> String {
        row.item.id.key == ClaudeModes.newSessionKey && row.item.id.source == .web ? "Start" : ActionPlanner.label(row.verb)
    }

    /// The ⌘↵ hint, only when it does something different from ↵ for this row.
    func commandLabel(_ row: ResultRow) -> String? {
        ActionPlanner.commandLabel(verb: row.verb, item: row.item, supported: registry.supportedActions(for: row.item))
    }

    /// The ⌥↵ hint, only when the row's source can show it in its own app.
    func optionLabel(_ row: ResultRow) -> String? {
        ActionPlanner.optionLabel(item: row.item, supported: registry.supportedActions(for: row.item))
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
