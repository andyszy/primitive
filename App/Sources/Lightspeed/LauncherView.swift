import AppKit
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import SwiftUI

struct LauncherView: View {
    let model: LauncherViewModel
    private typealias M = LauncherViewModel.Metrics

    // Every section has a fixed height so the panel can be sized before it is shown
    // (LauncherViewModel.panelHeight); nothing here is measured.
    var body: some View {
        VStack(spacing: 0) {
            searchRow.frame(height: M.field)
            chipRow.frame(height: M.chips)
            Rectangle().fill(.separator).frame(height: M.separator)
            Group {
                if let target = model.instructTarget {
                    TargetCard(item: target).padding(.horizontal, 8).padding(.vertical, M.listPadding / 2)
                } else {
                    resultList
                }
            }
            .frame(height: model.listHeight)
            notices
            footer.frame(height: M.footerLine).padding(.bottom, M.footerBottomPadding)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.measuredFooterFrame = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.measuredContentHeight = $0 }
        // Pinned to the top of whatever size the window is this frame: if SwiftUI and the
        // window disagree for a moment, only the bottom edge can be off, never the field.
        .frame(width: PanelController.width)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: field

    private var searchRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
            if model.mode != .global || model.preset.isNewSession {
                Text(model.preset.isNewSession ? "New session" : model.mode.isAddressBar
                     ? (model.origin.pageID != nil ? "Current page" : "Current tab")
                     : (model.origin.pageID != nil || Browser.engine == .lightspeed ? "New page" : "New tab"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            if let target = model.instructTarget {
                TargetChip(item: target)
            }
            SearchField(model: model, placeholder: placeholder)
                .frame(height: 30)
        }
        .padding(.leading, 18).padding(.trailing, 20)
    }

    private var placeholder: String {
        if model.isInstructing { return "Tell Claude what to do with this…" }
        if model.preset.isNewSession { return "New session: describe the task, or search" }
        if model.scope == .thisApp { return "Search \(model.title(for: .thisApp)) windows…" }
        if model.scope != .all { return "Search \(model.scope.title.lowercased())…" }
        return model.mode == .chromeNewTab ? "Search or type a URL" : "Search tabs, Claude, windows, apps, or type a URL"
    }

    // MARK: chips

    private var chipRow: some View {
        HStack(spacing: 4) {
            ForEach(model.visibleScopes) { s in
                Chip(
                    scope: s, title: model.title(for: s), count: model.counts[s] ?? 0, isOn: model.scope == s,
                    waiting: s == .claude ? model.waitingCount : 0
                )
                .onTapGesture { model.setScope(s) }
                .help("⌘\(s.id + 1)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
        .opacity(model.isInstructing ? 0.35 : 1)
        .allowsHitTesting(!model.isInstructing)
    }

    // MARK: list

    private var resultList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    if let title = model.sectionTitle {
                        Text(title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10).padding(.top, 4)
                            .frame(maxWidth: .infinity, minHeight: M.section, maxHeight: M.section, alignment: .leading)
                    }
                    if model.rows.isEmpty {
                        Text("Nothing here yet")
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: M.empty, maxHeight: M.empty)
                    }
                    ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                        RowView(row: row, selected: index == model.selectedIndex, model: model)
                            .id(row.id)
                            .contentShape(Rectangle())
                            // Only a click changes the selection; hovering never does.
                            .onTapGesture {
                                let flags = NSEvent.modifierFlags
                                model.click(index, key: flags.contains(.command) ? .command : flags.contains(.option) ? .option : .primary)
                            }
                    }
                    if model.moreCount > 0 {
                        Text("\(model.moreCount) more — type to search")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: M.more, maxHeight: M.more, alignment: .leading)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, M.listPadding / 2)
            }
            .scrollIndicators(.automatic)
            .onChange(of: model.selectedIndex) { _, new in
                if model.rows.indices.contains(new) { proxy.scrollTo(model.rows[new].id) }
            }
            .onChange(of: model.rows.first?.id) { _, first in
                if let first { proxy.scrollTo(first, anchor: .bottom) }
            }
        }
    }

    // MARK: notices + footer

    @ViewBuilder private var notices: some View {
        if let combo = model.hotkeyFallback {
            NoticeRow(
                symbol: "keyboard",
                text: "⌘Space belongs to Spotlight, so Lightspeed is on \(combo.display) for now.",
                button: "Keyboard Shortcuts…", action: model.openKeyboardShortcutsSettings)
        }
        if model.accessibilityNeeded {
            NoticeRow(
                symbol: "hand.raised",
                text: "Switching to windows needs Accessibility access.",
                button: "Allow…", action: model.requestAccessibility)
        }
    }

    private var footer: some View {
        let sel = model.selectedRow
        let resultCount = model.rows.filter { !$0.isSynthetic }.count
        let left: String =
            if model.query.isEmpty {
                switch model.mode {
                case .global: "Lightspeed"
                case .chromeAddressBar(_): "Lightspeed · from ⌘L"
                case .chromeNewTab: "Lightspeed · from ⌘T"
                }
            } else {
                "\(resultCount) result\(resultCount == 1 ? "" : "s")\(model.scope == .all ? "" :  " in \(model.title(for: model.scope))")"
            }
        if model.isInstructing {
            return AnyView(HStack(spacing: 14) {
                Group {
                    if let error = model.dispatchError {
                        Text(error).foregroundStyle(.red)
                    } else {
                        Text(model.isDispatching ? "Opening Claude…" : "Instruction for Claude")
                    }
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                KeyHint(keys: ["↵"], label: "Dispatch")
                KeyHint(keys: ["esc"], label: nil)
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.leading, 18).padding(.trailing, 14)
            .overlay(alignment: .top) { Divider().opacity(0.6) })
        }
        return AnyView(HStack(spacing: 14) {
            Text(left).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            KeyHint(keys: ["↑", "↓"], label: "Move")
            KeyHint(keys: ["↵"], label: sel.map(model.verbLabel) ?? "Open")
            if let sel, let l = model.commandLabel(sel) { KeyHint(keys: ["⌘↵"], label: l) }
            if let sel, let l = model.optionLabel(sel) { KeyHint(keys: ["⌥↵"], label: l) }
            if let sel, Instructable.accepts(sel.item) { KeyHint(keys: ["⇥"], label: "Instruct") }
            if let sel, let l = model.closeLabel(sel) { KeyHint(keys: ["⌘⌫"], label: l) }
            KeyHint(keys: ["esc"], label: nil)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.leading, 18).padding(.trailing, 14)
        .overlay(alignment: .top) { Divider().opacity(0.6) })
    }
}

// MARK: - Pieces

/// A small rounded label in the badge's own color (a Chrome profile's color), or a quiet
/// gray one when there is no color.
private struct BadgePill: View {
    let text: String
    let rgb: UInt32?
    let selected: Bool

    var body: some View {
        let fill: Color = rgb.map(Self.color) ?? (selected ? Color.white.opacity(0.2) : Color.primary.opacity(0.08))
        let ink: Color = rgb.map { Self.isLight($0) ? Color.black.opacity(0.8) : .white }
            ?? (selected ? .white : .secondary)
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(ink)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(selected && rgb != nil ? 0.5 : 0), lineWidth: 1))
    }

    static func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    static func isLight(_ rgb: UInt32) -> Bool {
        let r = Double((rgb >> 16) & 0xFF), g = Double((rgb >> 8) & 0xFF), b = Double(rgb & 0xFF)
        return 0.299 * r + 0.587 * g + 0.114 * b > 160
    }
}

private struct Chip: View {
    let scope: Scope
    let title: String
    let count: Int
    let isOn: Bool
    let waiting: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .medium))
            if scope != .all {
                Text("\(count)").font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor.opacity(0.75)) : AnyShapeStyle(.tertiary))
            }
        }
        .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        .padding(.leading, 9).padding(.trailing, waiting > 0 ? 15 : 9)
        .frame(height: 24)
        .background(isOn ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .topTrailing) {
            if waiting > 0 {
                Text("\(waiting)")
                    .font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).frame(minWidth: 14, minHeight: 14)
                    .background(Color.accentColor, in: Capsule())
                    .offset(x: 1, y: 1)
                    .help("\(waiting) waiting for you")
            }
        }
        .opacity(scope != .all && count == 0 ? 0.38 : 1)
        .contentShape(Rectangle())
    }
}

private struct RowView: View {
    let row: ResultRow
    let selected: Bool
    let model: LauncherViewModel

    private var item: Item { row.item }
    private var showsDetail: Bool { LauncherViewModel.showsDetail(item, selected: selected) }
    private var primary: Color { selected ? .white : .primary }
    private var secondary: AnyShapeStyle { selected ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary) }
    private var tertiary: AnyShapeStyle { selected ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.tertiary) }

    var body: some View {
        HStack(spacing: 10) {
            IconView(item: item, selected: selected)
            Text(kindLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tertiary)
                .lineLimit(1)
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(highlightedTitle)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    subtitle
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                }
                if showsDetail, let detail = item.detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            // The badge (a Chrome profile's account) sits apart from the title, so a long title
            // or the selected row's URL line can't push it out of view.
            if let badge = item.badge {
                BadgePill(text: badge, rgb: item.badgeColor, selected: selected)
            }
            if let when = RelativeTime.string(item.lastUsed, now: Date()), item.kind != .app, item.kind != .bookmark {
                Text(when)
                    .font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(tertiary)
            }
            if selected {
                HStack(spacing: 5) {
                    Text(model.verbLabel(row))
                    Text("↵")
                        .font(.system(size: 11))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: showsDetail ? LauncherViewModel.Metrics.tallRow : LauncherViewModel.Metrics.row)
        .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var kindLabel: String {
        switch item.kind {
        case .tab: "Tab"
        case .session: "Claude"
        case .window: "Window"
        case .app: "App"
        case .history: "History"
        case .bookmark: "Bookmark"
        case .web: item.id.key == "ask" ? "Ask" : item.id.key == ClaudeModes.newSessionKey ? "Claude" : "Web"
        }
    }

    @ViewBuilder private var subtitle: some View {
        let base = Text(item.subtitle ?? "").foregroundStyle(secondary)
        let status: Text =
            switch item.status {
            case .waiting:
                Text(" · \(Text("waiting for you").fontWeight(.medium).foregroundStyle(selected ? Color.white : Color.accentColor))")
            case .running: Text(" · running")
            default: Text("")
            }
        Text("\(base)\(status)").foregroundStyle(secondary)
    }

    private var highlightedTitle: AttributedString {
        let title = item.title
        let offsets = row.titleOffsets
        guard !offsets.isEmpty else { return AttributedString(title) }
        let chars = Array(title)
        var marked = [Bool](repeating: false, count: chars.count)
        for r in offsets {
            for i in r where i >= 0 && i < chars.count { marked[i] = true }
        }
        var out = AttributedString()
        var i = 0
        while i < chars.count {
            let on = marked[i]
            var j = i
            while j < chars.count, marked[j] == on { j += 1 }
            var part = AttributedString(String(chars[i..<j]))
            if on {
                part.font = .system(size: 14, weight: .bold)
                if selected {
                    part.underlineStyle = .single
                } else {
                    part.foregroundColor = .accentColor
                }
            }
            out += part
            i = j
        }
        return out
    }
}

/// The instruct-mode target, pinned left of the field.
private struct TargetChip: View {
    let item: Item
    var body: some View {
        HStack(spacing: 6) {
            IconView(item: item, selected: false).scaleEffect(0.75).frame(width: 18, height: 18)
            Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
        }
        .padding(.leading, 6).padding(.trailing, 9)
        .frame(maxWidth: 220, minHeight: 26, maxHeight: 26, alignment: .leading)
        .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Replaces the result list in instruct mode: what the instruction is about, and what ↵ does.
private struct TargetCard: View {
    let item: Item

    private var line: String {
        switch item.kind {
        case .tab: item.url?.absoluteString ?? "Chrome tab"
        case .window: "\(item.subtitle ?? "App") · window"
        case .app: "App" + (item.bundleID.map { " · \($0)" } ?? "")
        case .session: item.subtitle.map { "Claude session · \($0)" } ?? "Claude session"
        default: item.subtitle ?? ""
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconView(item: item, selected: false).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if let badge = item.badge {
                        Text(badge.uppercased()).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                }
                Text(line).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Text("Opens a new Claude session with this instruction")
                    .font(.system(size: 12)).foregroundStyle(Color.accentColor).padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: LauncherViewModel.Metrics.card, maxHeight: LauncherViewModel.Metrics.card, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct NoticeRow: View {
    let symbol: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(text).lineLimit(1)
            Spacer(minLength: 8)
            Button(button, action: action)
                .controlSize(.small)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18)
        .frame(height: LauncherViewModel.Metrics.notice)
        .overlay(alignment: .top) { Divider().opacity(0.6) }
    }
}

private struct KeyHint: View {
    let keys: [String]
    let label: String?

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(keys, id: \.self) { k in
                    Text(k)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .frame(minWidth: 18)
                        .padding(.horizontal, 3).padding(.vertical, 1)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            if let label { Text(label).lineLimit(1) }
        }
        .fixedSize()
    }
}

enum RelativeTime {
    static func string(_ date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let m = now.timeIntervalSince(date) / 60
        switch m {
        case ..<1: return "now"
        case ..<60: return "\(Int(m.rounded()))m ago"
        case ..<1440: return "\(Int((m / 60).rounded()))h ago"
        case ..<2880: return "yesterday"
        default: return "\(Int((m / 1440).rounded()))d ago"
        }
    }
}

// MARK: - Search field

/// An NSTextField so the panel controls focus and selection precisely. Navigation keys are
/// handled by `LauncherPanel.sendEvent` before they reach the field.
struct SearchField: NSViewRepresentable {
    let model: LauncherViewModel
    let placeholder: String

    func makeNSView(context: Context) -> LauncherTextField {
        let field = LauncherTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 22)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        LauncherTextField.current = field
        return field
    }

    func updateNSView(_ field: LauncherTextField, context: Context) {
        if field.stringValue != model.query { field.stringValue = model.query }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: LauncherViewModel
        init(model: LauncherViewModel) { self.model = model }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            MainActor.assumeIsolated { model.setQuery(field.stringValue) }
        }
    }
}

final class LauncherTextField: NSTextField {
    /// The one search field; the panel controller focuses it on show.
    @MainActor static weak var current: LauncherTextField?
}
