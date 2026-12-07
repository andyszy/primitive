import Foundation
import LightspeedCore
import LightspeedEngine

/// De-duplication for the empty-query recents list (All scope only).
///
/// - An app row is hidden when one of its windows is listed (same `bundleID`).
/// - A window row of an app whose tabs are listed (Chrome, Arc, Safari, Terminal…), or a Claude
///   window row when Claude sessions are listed, is hidden, since those rows are the better way in.
///   The first two rows ("where you are now" and the flip-back target) are never hidden, so
///   ↵ on an empty query always returns to the previous app, even when that was Claude or Chrome.
public enum RecentsDedupe {
    public static let chromeBundleID = "com.google.Chrome"
    public static let claudeBundleID = "com.anthropic.claudefordesktop"

    /// `tabApps`: bundle ids of apps with `.tab` items in the snapshot. `hasSessions`: whether
    /// any Claude `.session` items exist.
    public static func apply(
        _ results: Results, tabApps: Set<String>, hasSessions: Bool
    ) -> Results {
        let rows = results.rows
        let hiddenWindowApps = tabApps.union(hasSessions ? [claudeBundleID] : [])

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
