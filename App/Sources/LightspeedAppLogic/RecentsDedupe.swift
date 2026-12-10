import Foundation
import LightspeedCore
import LightspeedEngine

/// De-duplication for the empty-query recents list (All scope only).
///
/// - An app row is hidden when one of its windows is listed (same `bundleID`).
/// - A Google Chrome or Claude *window* row is hidden only when the snapshot has tab items
///   (for Chrome) or session items (for Claude), since those rows are the better way in.
///   The first two rows ("where you are now" and the flip-back target) are never hidden, so
///   ↵ on an empty query always returns to the previous app, even when that was Claude or Chrome.
public enum RecentsDedupe {
    public static let chromeBundleID = "com.google.Chrome"
    public static let claudeBundleID = "com.anthropic.claudefordesktop"

    /// `hasTabs` / `hasSessions`: whether any `.tab` / `.session` items exist in the snapshot.
    public static func apply(
        _ results: Results, hasTabs: Bool, hasSessions: Bool
    ) -> Results {
        let rows = results.rows
        let hiddenWindowApps: Set<String> = Set(
            [hasTabs ? chromeBundleID : nil, hasSessions ? claudeBundleID : nil].compactMap { $0 })

        let flipRows = Set(rows.prefix(2).map(\.item.id))
        func hidesWindow(_ item: Item) -> Bool {
            !flipRows.contains(item.id) && item.kind == .window && item.bundleID.map(hiddenWindowApps.contains) == true
        }
        // Windows that will actually be shown decide which app rows go.
        let listedWindowApps = Set(rows.compactMap { r -> String? in
            guard r.item.kind == .window, !hidesWindow(r.item) else { return nil }
            return r.item.bundleID
        })
        func keep(_ item: Item) -> Bool {
            if hidesWindow(item) { return false }
            if item.kind == .app, let b = item.bundleID, listedWindowApps.contains(b) { return false }
            return true
        }

        return filter(results, keep: keep)
    }

    /// For a typed query (All scope): hide Chrome and Claude window rows when tabs or sessions
    /// exist, because a Chrome window's title is just its active tab's title, so the same page
    /// would show twice. App rows stay, so "chrome" still finds the app.
    public static func applyToSearch(_ results: Results, hasTabs: Bool, hasSessions: Bool) -> Results {
        let hiddenWindowApps: Set<String> = Set(
            [hasTabs ? chromeBundleID : nil, hasSessions ? claudeBundleID : nil].compactMap { $0 })
        guard !hiddenWindowApps.isEmpty else { return results }
        return filter(results) { item in
            !(item.kind == .window && item.bundleID.map(hiddenWindowApps.contains) == true)
        }
    }

    private static func filter(_ results: Results, keep: (Item) -> Bool) -> Results {
        let rows = results.rows
        var out = results
        out.rows = rows.filter { keep($0.item) }
        // Keep the engine's chosen row selected if it survived; otherwise keep the position.
        if let sel = results.selectedRow, let i = out.rows.firstIndex(where: { $0.item.id == sel.item.id }) {
            out.selectedIndex = i
        } else {
            let removedBefore = rows.prefix(results.selectedIndex).filter { !keep($0.item) }.count
            out.selectedIndex = out.rows.isEmpty ? 0 : min(max(results.selectedIndex - removedBefore, 0), out.rows.count - 1)
        }
        return out
    }
}
