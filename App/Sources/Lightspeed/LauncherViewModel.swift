import AppKit
import LightspeedCore
import Observation

@MainActor
@Observable
final class LauncherViewModel {
    private(set) var query = ""
    private(set) var scope: Scope = .all
    private(set) var mode: SummonMode = .global
    private(set) var rows: [ResultRow] = []
    private(set) var counts: [Scope: Int] = [:]
    private(set) var sectionTitle: String?
    var selectedIndex = 0

    /// Set when ⌘Space could not be used and Lightspeed fell back to another combo.
    var hotkeyFallback: KeyCombo?
    var accessibilityNeeded = false

    /// Bumped on every show so the text field re-selects its text.
    private(set) var showGeneration = 0

    @ObservationIgnored private let engine: any SearchEngine
    @ObservationIgnored private let registry: SourceRegistry
    @ObservationIgnored var requestHide: () -> Void = {}
    @ObservationIgnored var contentHeightChanged: (CGFloat) -> Void = { _ in }

    init(engine: any SearchEngine, registry: SourceRegistry) {
        self.engine = engine
        self.registry = registry
    }

    var selectedRow: ResultRow? { rows.indices.contains(selectedIndex) ? rows[selectedIndex] : nil }

    var waitingCount: Int {
        registry.snapshot.items.lazy.filter { $0.kind == .session && $0.status == .waiting }.count
    }

    // MARK: search

    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        refresh(keepSelection: false)
    }

    /// New snapshot from the registry: re-run the search, keep the selected row if it survives.
    func catalogChanged() {
        IconLoader.shared.prefetch(registry.snapshot.items.map(\.icon))
        refresh(keepSelection: true)
    }

    func refresh(keepSelection: Bool) {
        let previous = keepSelection ? selectedRow?.id : nil
        let result = engine.search(text: query, scope: scope, mode: mode, snapshot: registry.snapshot, now: Date())
        rows = result.rows
        counts = result.counts
        sectionTitle = result.sectionTitle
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
        showGeneration += 1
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

    /// ⇥ / ⇧⇥: step through the chips, skipping ones with no matches while typing.
    func cycleScope(_ direction: Int) {
        let all = Scope.allCases
        var i = scope.rawValue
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

    func activateSelected(alternate: Bool) {
        guard let row = selectedRow else { return }
        activate(row, alternate: alternate)
    }

    func click(_ index: Int, alternate: Bool) {
        guard rows.indices.contains(index) else { return }
        selectedIndex = index
        activate(rows[index], alternate: alternate)
    }

    private func activate(_ row: ResultRow, alternate: Bool) {
        let action = alternate ? alternateAction(for: row.item) : .activate
        let item = row.item
        requestHide()
        Task {
            do { try await registry.perform(action, on: item) } catch { Log.error("perform \(action.rawValue) on \(item.id) failed: \(error)") }
        }
    }

    // MARK: labels

    func alternateAction(for item: Item) -> ActionKind {
        let supported = registry.supportedActions(for: item)
        return [.openStandalone, .revealInNativeNav].first(where: supported.contains) ?? .activate
    }

    func verb(for item: Item) -> String {
        switch item.kind {
        case .tab, .window: "Switch"
        case .session: "Resume"
        case .app: item.isOpen ? "Switch" : "Open"
        case .history, .bookmark, .web:
            if item.id.key == "ask-claude" { "Ask" } else if item.id.key == "google" { "Search" } else if mode == .chromeAddressBar { "Go" } else { "Open" }
        }
    }

    func alternateVerb(for item: Item) -> String {
        if item.kind == .web || item.kind == .history || item.kind == .bookmark {
            return mode == .chromeNewTab ? "New Window" : "New Tab"
        }
        switch alternateAction(for: item) {
        case .openStandalone: return "New Window"
        case .revealInNativeNav: return "Reveal"
        case .activate: return verb(for: item)
        }
    }

    // MARK: notices

    func requestAccessibility() {
        Permissions.requestAccessibility()
        // Clear the notice once the user flips the switch in System Settings.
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
