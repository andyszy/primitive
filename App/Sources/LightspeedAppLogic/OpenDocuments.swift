import Foundation
import LightspeedCore

/// Folds a recent folder (a `.document` from VS Code, Cursor or Zed) into its app's window row
/// when that window is open, so a search finds one row instead of two.
///
/// Editors title a window `<file> — <folder>` or `<folder> — <file>` (any of " — ", " - ",
/// " – " between parts). A document matches a window of the same app when one part of the
/// title equals the document's title (or `<title> (Workspace)`). The window row stays (it is what focus tracking and ↵
/// switch to), gains the folder's searchable words, and the document row is dropped.
public enum OpenDocuments {
    static let separators = [" — ", " – ", " - "]

    static func parts(of title: String) -> Set<String> {
        var pieces = [title]
        for sep in separators { pieces = pieces.flatMap { $0.components(separatedBy: sep) } }
        return Set(pieces.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    public static func merge(_ items: [Item]) -> [Item] {
        // Windows by app, only for apps that have documents.
        let docApps = Set(items.lazy.filter { $0.kind == .document }.compactMap(\.bundleID))
        guard !docApps.isEmpty else { return items }
        var windowIndex: [String: [(index: Int, parts: Set<String>)]] = [:]
        for (i, it) in items.enumerated() where it.kind == .window {
            guard let b = it.bundleID, docApps.contains(b) else { continue }
            windowIndex[b, default: []].append((i, parts(of: it.title)))
        }
        guard !windowIndex.isEmpty else { return items }

        var out = items
        var drop = Set<Int>()
        var claimed = Set<Int>()
        for (i, doc) in items.enumerated() where doc.kind == .document {
            guard let b = doc.bundleID, let windows = windowIndex[b],
                let w = windows.first(where: { !claimed.contains($0.index) && ($0.parts.contains(doc.title) || $0.parts.contains(doc.title + " (Workspace)")) })
            else { continue }
            claimed.insert(w.index)
            drop.insert(i)
            var window = out[w.index]
            window.keywords += [doc.title] + (doc.subtitle.map { [$0] } ?? []) + doc.keywords
            if window.subtitle == nil || window.subtitle?.isEmpty == true { window.subtitle = doc.subtitle }
            out[w.index] = window
        }
        return drop.isEmpty ? items : out.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }
}
