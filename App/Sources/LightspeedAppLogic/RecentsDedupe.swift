import Foundation
import LightspeedCore
import LightspeedEngine

/// De-duplication for the empty-query recents list (All scope only).
///
/// - An app row is hidden when one of its windows is listed (same `bundleID`).
/// - A Google Chrome or Claude *window* row is hidden only when the snapshot has tab items
///   (for Chrome) or session items (for Claude), since those rows are the better way in.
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

        func hidesWindow(_ item: Item) -> Bool {
            item.kind == .window && item.bundleID.map(hiddenWindowApps.contains) == true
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
