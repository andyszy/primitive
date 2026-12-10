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
    /// Set when ⌘L / ⌘T came from one of Primitive's own page windows.
    private(set) var origin: PageOrigin = .elsewhere
    /// The app the panel was summoned over (not Chrome, which has Tabs, nor Primitive): drives
    /// the "this app" chip, titled with the app's name. In Claude, ChatGPT or Copilot it lists
    /// that app's sessions.
    private(set) var thisApp: (bundleID: String, name: String)?
    private(set) var rows: [ResultRow] = []
    private(set) var counts: [Scope: Int] = [:]
    var selectedIndex = 0 { didSet { if oldValue != selectedIndex { layoutChanged() } } }
    /// Recents beyond the first `recentsLimit` ("N more — type to search").
    private(set) var moreCount = 0
    /// Set by the panel controller from the current screen (60% of its visible height).
    var maxPanelHeight: CGFloat = 600
    static let recentsLimit = 9

    /// Set when ⌘Space could not be used and Primitive fell back to another combo.
    var hotkeyFallback: KeyCombo? { didSet { layoutChanged() } }
    /// Set by the app delegate: once Spotlight lets go of ⌘Space, make sure Primitive holds it.
    /// Returns true when ⌘Space is Primitive's.
    @ObservationIgnored var claimCommandSpace: () -> Bool = { false }
    var accessibilityNeeded = false { didSet { if oldValue != accessibilityNeeded { layoutChanged() } } }
    private(set) var waitingCount = 0

    @ObservationIgnored private let registry: SourceRegistry
    /// What the user picked for what they typed; lifts those rows next time (engine rules 20–23).
    @ObservationIgnored var picks = PickStore(file: nil)
    @ObservationIgnored var requestHide: () -> Void = {}
    /// Esc: hide, and give focus back to the page it was summoned from.
    @ObservationIgnored var requestDismiss: () -> Void = {}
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
        if dispatchError != nil { dispatchError = nil }
        if isInstructing { return }  // the instruction text; the list is a fixed card
        refresh(keepSelection: false)
    }

    // MARK: instruct mode (⇥ attaches an instruction to the selected row, ↵ dispatches it)

    /// The row an instruction is being written for.
    private(set) var instructTarget: Item?
    var isInstructing: Bool { instructTarget != nil }
    @ObservationIgnored private var savedSearch: (query: String, scope: Scope, selectedID: String?, selectedIndex: Int)?
    @ObservationIgnored private var catalogDirty = false
    /// Which dispatcher ↵ uses (UserDefaults `dispatcher`); the self-test points it at a temp outbox.
    @ObservationIgnored var makeDispatcher: () -> any ClaudeDispatcher = { Dispatchers.current() }
    @ObservationIgnored var dispatchStore: DispatchStore = Dispatchers.store
    /// Called when a dispatch finishes (the self-test waits on it).
    @ObservationIgnored var onDispatched: ((DispatchRequest, Result<DispatchReceipt, any Error>) -> Void)?

    /// Shown in the footer when ↵ couldn't hand the instruction to Claude; the panel stays open.
    private(set) var dispatchError: String?
    private(set) var isDispatching = false

    /// ⇥: only tabs, windows and apps take an instruction.
    @discardableResult
    func beginInstruction() -> Bool {
        guard !isInstructing, let row = selectedRow, Instructable.accepts(row.item) else { return false }
        savedSearch = (query, scope, row.id, selectedIndex)
        instructTarget = row.item
        query = ""
        layoutChanged()
        return true
    }

    /// ⌫ on an empty field: back to the search exactly as it was.
    func endInstruction() {
        guard let saved = savedSearch, !isDispatching else { return }
        dispatchError = nil
        instructTarget = nil
        savedSearch = nil
        query = saved.query
        scope = saved.scope
        if catalogDirty {
            catalogDirty = false
            refresh(keepSelection: false)
            if let id = saved.selectedID, let i = rows.firstIndex(where: { $0.id == id }) { selectedIndex = i }
        } else {
            selectedIndex = saved.selectedIndex
        }
        layoutChanged()
    }

    /// ↵ in instruct mode: hand the request to the dispatcher, then close. If that fails, the
    /// panel stays open with the error in the footer. Empty text does nothing.
    func dispatchInstruction() {
        guard let target = instructTarget, !isDispatching else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let request = DispatchRequest(target: target, instruction: text, context: Dispatchers.context(for: target))
        let dispatcher = makeDispatcher()
        let store = dispatchStore
        let done = onDispatched
        isDispatching = true
        dispatchError = nil
        Task {
            do {
                let receipt = try await dispatcher.dispatch(request)
                do { try store.record(request) } catch { Log.error("dispatch record failed: \(error.localizedDescription)") }
                isDispatching = false
                if instructTarget?.id == target.id {
                    instructTarget = nil
                    savedSearch = nil
                    requestHide()
                }
                done?(request, .success(receipt))
            } catch {
                Log.error("dispatch failed: \(error.localizedDescription)")
                isDispatching = false
                dispatchError = error.localizedDescription
                layoutChanged()
                done?(request, .failure(error))
            }
        }
    }

    /// A new snapshot was swapped in: re-run the search, keep the selected row if it survives.
    func catalogChanged() {
        if isInstructing {
            // Keep the saved search exactly as it was; re-run it when the mode ends.
            catalogDirty = true
            waitingCount = registry.waitingCount
            return
        }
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
        let now = Date()
        var result = search(
            Query(text: query, scope: scope, mode: mode, now: now, maxRows: empty ? 1000 : Query.defaultMaxRows,
                  appBundleID: thisApp?.bundleID, learned: empty ? .none : picks.scores(for: query, now: now)),
            in: snapshot)
        if empty, scope == .all, !preset.isNewSession {
            result = RecentsDedupe.apply(result, hasTabs: registry.hasTabs, hasSessions: registry.hasSessions)
        } else if !empty, scope == .all, !preset.isNewSession {
            result = RecentsDedupe.applyToSearch(result, hasTabs: registry.hasTabs, hasSessions: registry.hasSessions)
        }
        if case .claudeNewSession(let folder) = preset, scope == .all {
            result = ClaudeModes.newSessionResults(result, text: query, folder: folder)
        }
        if !preset.isNewSession {
            result.rows = BrowserRouting.relabel(result.rows, mode: mode, engine: Browser.engine, origin: origin)
        }
        if !closing.isEmpty { result.rows.removeAll { closing.keys.contains($0.item.id) } }
        // Empty query: show the first few in the engine's order, and say how many more there are.
        if empty, !preset.isNewSession, result.rows.count > Self.recentsLimit {
            moreCount = result.rows.count - Self.recentsLimit
            result.rows = Array(result.rows.prefix(Self.recentsLimit))
        } else {
            moreCount = 0
        }
        rows = result.rows.filter { !closing.keys.contains($0.item.id) }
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
        /// The target card shown in instruct mode.
        static let card: CGFloat = 96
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
        if isInstructing { return Metrics.listPadding + Metrics.card }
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

    func prepareForShow(
        mode: SummonMode, prefill: String? = nil, snapshot: Snapshot? = nil, preset: PanelPreset = .none,
        origin: PageOrigin = .elsewhere
    ) {
        self.origin = origin
        presentationSnapshot = snapshot
        dispatchError = nil
        instructTarget = nil
        savedSearch = nil
        catalogDirty = false
        self.mode = mode
        self.preset = preset
        thisApp = Self.thisApp(NSWorkspace.shared.frontmostApplication)
        scope = preset.scope == .thisApp && thisApp == nil ? .all : preset.scope
        // Every summon starts fresh (or from the prefill), so ⌘Space ↵ always flips back.
        query = prefill ?? ""
        refreshNotices()
        waitingCount = registry.waitingCount
        refresh(keepSelection: false)
    }

    // MARK: keyboard

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + rows.count) % rows.count
    }

    /// The chips to show: `.thisApp` only when the panel came up over an app without its own scope.
    var visibleScopes: [Scope] { Scope.allCases.filter { $0 != .thisApp || thisApp != nil } }

    func title(for s: Scope) -> String { s == .thisApp ? (thisApp?.name ?? s.title) : s.title }

    static func thisApp(_ app: NSRunningApplication?) -> (bundleID: String, name: String)? {
        guard let app, let bid = app.bundleIdentifier,
            ![TakeoverApp.chrome.bundleID, TakeoverApp.ownBundleID].contains(bid)
        else { return nil }
        return (bid, app.localizedName ?? bid)
    }

    func setScope(_ s: Scope) {
        guard s != scope, visibleScopes.contains(s) else { return }
        scope = s
        refresh(keepSelection: false)
    }

    /// Esc always dismisses in one press. The next summon starts fresh anyway (text, scope
    /// and any half-typed instruction are reset in prepareForShow).
    func escape() {
        requestDismiss()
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

    // MARK: ⌘⌫ close

    /// Rows closed with ⌘⌫, hidden until their source drops them (or the close fails, or
    /// `closeGrace` passes: an app that asked to save keeps its window, and the row returns).
    @ObservationIgnored private var closing: [ItemID: Date] = [:]
    static let closeGrace: TimeInterval = 5

    func canClose(_ row: ResultRow) -> Bool {
        !row.isSynthetic && registry.supportedActions(for: row.item).contains(.close)
    }

    /// The ⌘⌫ hint: what closing means for this row.
    func closeLabel(_ row: ResultRow) -> String? {
        guard canClose(row) else { return nil }
        return row.item.kind == .app ? "Quit" : "Close"
    }

    /// ⌘⌫: close the selected item where it lives (tab, window, page; quit an app). The panel
    /// stays open with the next row selected, so several can go in a row.
    func closeSelected() {
        guard let row = selectedRow, canClose(row) else {
            NSSound.beep()
            return
        }
        let item = row.item
        let now = Date()
        closing = closing.filter { now.timeIntervalSince($0.value) < Self.closeGrace }
        closing[item.id] = now
        // Select the neighbour (next, else previous) before the row goes.
        if selectedIndex + 1 < rows.count { selectedIndex += 1 } else if selectedIndex > 0 { selectedIndex -= 1 }
        refresh(keepSelection: true)
        Log.notice("close: \(item.kind.rawValue) on \(item.id.source.rawValue)")
        Task {
            do {
                try await registry.close(item)
            } catch {
                Log.error("close on \(item.id) failed: \(error)")
                closing[item.id] = nil
                NSSound.beep()
                refresh(keepSelection: true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeGrace) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.closing[item.id] == now else { return }
                self.closing[item.id] = nil
                self.refresh(keepSelection: true)
            }
        }
    }

    private func activate(_ row: ResultRow, key: ActKey) {
        let item = row.item
        let plan = BrowserRouting.adjust(
            ActionPlanner.plan(verb: row.verb, item: item, key: key, supported: registry.supportedActions(for: item)),
            item: item, engine: Browser.engine, origin: origin)
        guard plan != .none else {
            NSSound.beep()
            return
        }
        if !preset.isNewSession { picks.record(text: query, item: item) }
        // Hide first, then hand activation to the target app (macOS cooperative activation:
        // only the app that has it can give it away, so yield before the source activates).
        registry.noteLeavingCurrent()
        requestHide()
        yieldActivation(toAppFor: item, plan: plan, verb: row.verb, key: key)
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
            ChromeIntegration.open(url, verb: row.verb, key: key, mode: mode, origin: origin)
        case .none:
            break
        }
    }

    private func yieldActivation(toAppFor item: Item, plan: ActionPlan, verb: Verb, key: ActKey) {
        let bundleID: String? =
            switch plan {
            case .openURL(let url):
                switch ChromeIntegration.route(url, verb: verb, key: key, mode: mode, origin: origin) {
                case .primitiveNewPage, .primitiveNavigate: nil  // our own window
                case .chromeCurrentTab, .chromeNewTab: ChromeIntegration.bundleID
                case .system: NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
                }
            default:
                item.bundleID
                    ?? (item.kind == .session ? RecentsDedupe.claudeBundleID : nil)
                    ?? (item.kind == .tab || item.kind == .history || item.kind == .bookmark ? RecentsDedupe.chromeBundleID : nil)
                    ?? windowOwnerBundleID(item)
            }
        guard let bundleID, bundleID != Bundle.main.bundleIdentifier, bundleID != Browser.bundleID else { return }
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

    /// Re-checks both notices on every show, so a grant or a shortcut change made in System
    /// Settings clears its notice without a relaunch.
    private func refreshNotices() {
        let trusted = AXIsProcessTrusted()
        if accessibilityNeeded == trusted { accessibilityNeeded = !trusted }
        // The windows list was read before the grant: read it again now.
        if trusted, let windows = Composition.windowsSource, windows.needsAccessibility { windows.refreshSoon() }
        if hotkeyFallback != nil, !SpotlightShortcut.ownsCommandSpace(), claimCommandSpace() {
            hotkeyFallback = nil
            Log.notice("hotkey: Spotlight let go of ⌘Space; Primitive has it now")
        }
    }

    /// The notice's button. The first time, macOS shows its own Accessibility prompt (which also
    /// adds Primitive to the list in Settings); after that it opens the Accessibility pane.
    /// Watches for the grant for up to 10 minutes; each show checks again after that.
    func requestAccessibility() {
        requestHide()
        Permissions.requestAccessibility()
        accessibilityWatch?.cancel()
        accessibilityWatch = Task { @MainActor in
            for _ in 0..<1200 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                if AXIsProcessTrusted() {
                    accessibilityNeeded = false
                    Composition.windowsSource?.refreshSoon()
                    Log.notice("permissions: accessibility granted")
                    return
                }
            }
        }
    }
    @ObservationIgnored private var accessibilityWatch: Task<Void, Never>?

    func openKeyboardShortcutsSettings() {
        requestHide()
        NSWorkspace.shared.open(SpotlightShortcut.settingsURL)
    }
}
