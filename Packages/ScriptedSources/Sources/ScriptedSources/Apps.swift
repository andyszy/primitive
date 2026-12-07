import AppKit
import Foundation
import LightspeedCore

/// The scripted sources. Each costs nothing while its app isn't installed (no source is made)
/// or isn't running (no Apple event is sent).
public enum ScriptedSources {
    public static func all(installedOnly: Bool = true) -> [ScriptedSource] {
        configs.filter { c in
            !installedOnly || NSWorkspace.shared.urlForApplication(withBundleIdentifier: c.bundleID) != nil
        }.map { ScriptedSource($0) }
    }

    static let configs: [ScriptConfig] = [safari, terminal, iterm, notes, ghostty]

    // MARK: Safari

    static let safari = ScriptConfig(
        id: "safari", displayName: "Safari", bundleID: "com.apple.Safari",
        // 3 + one per window Apple events. `current tab` is read per window because chaining
        // `index of current tab of every window` isn't dependable across apps.
        listScript: """
            tell application id "com.apple.Safari"
                set ids to id of every window
                set titles to name of every tab of every window
                set urls to URL of every tab of every window
                set actives to {}
                repeat with w in windows
                    try
                        set end of actives to index of current tab of w
                    on error
                        set end of actives to 0
                    end try
                end repeat
                return {ids, titles, urls, actives}
            end tell
            """,
        parse: { parseSafari($0) },
        activateScript: { key in
            guard let (w, i) = intKey(key) else { return nil }
            return """
                tell application id "com.apple.Safari"
                    set w to first window whose id is \(w)
                    set current tab of w to tab \(i) of w
                    set index of w to 1
                    activate
                end tell
                """
        },
        closeScript: { key in
            guard let (w, i) = intKey(key) else { return nil }
            return """
                tell application id "com.apple.Safari"
                    close tab \(i) of (first window whose id is \(w))
                end tell
                """
        })

    static func parseSafari(_ d: NSAppleEventDescriptor) -> [Item] {
        tabRows(d, perTab: 2, perWindow: 1).map { r in
            let title = r.cells[0]?.text ?? ""
            let urlString = r.cells[1]?.text ?? ""
            let url = URL(string: urlString).flatMap { $0.scheme == nil ? nil : $0 }
            let host = url?.host
            let active = (r.windowCells[0]?.int32Value).map(Int.init) == r.index
            return Item(
                id: ItemID(source: "safari", key: r.key), kind: .tab,
                title: title.isEmpty ? (host ?? "Untitled") : title,
                subtitle: host, keywords: active ? ["active"] : [], url: url, isOpen: true,
                icon: url.map { .favicon(pageURL: $0) } ?? .bundleID("com.apple.Safari"),
                bundleID: "com.apple.Safari")
        }
    }

    // MARK: Terminal

    static let terminal = ScriptConfig(
        id: "terminal", displayName: "Terminal", bundleID: "com.apple.Terminal",
        // 4 Apple events. Working directory and command come from `TTYProcesses`, not AppleScript.
        listScript: """
            tell application id "com.apple.Terminal"
                set ids to id of every window
                set ttys to tty of every tab of every window
                set customs to custom title of every tab of every window
                set sels to selected of every tab of every window
                return {ids, ttys, customs, sels}
            end tell
            """,
        parse: { parseTerminal($0, info: TTYProcesses.foreground(tty:)) },
        activateScript: { key in
            guard let (w, i) = intKey(key) else { return nil }
            return """
                tell application id "com.apple.Terminal"
                    set w to first window whose id is \(w)
                    set selected of tab \(i) of w to true
                    set index of w to 1
                    activate
                end tell
                """
        },
        closeScript: { key in
            guard let (w, i) = intKey(key) else { return nil }
            // Unverified live: the last tab closes its window, since a tab may not answer `close`.
            return """
                tell application id "com.apple.Terminal"
                    set w to first window whose id is \(w)
                    if (count of tabs of w) is 1 then
                        close w saving no
                    else
                        close tab \(i) of w saving no
                    end if
                end tell
                """
        })

    static func parseTerminal(
        _ d: NSAppleEventDescriptor, info: (String) -> TTYInfo?, home: String = NSHomeDirectory()
    ) -> [Item] {
        tabRows(d, perTab: 3, perWindow: 0).map { r in
            let tty = r.cells[0]?.text ?? ""
            let custom = r.cells[1]?.text ?? ""
            return terminalItem(
                source: "terminal", app: "Terminal", bundleID: "com.apple.Terminal", key: r.key,
                info: tty.isEmpty ? nil : info(tty), fallbackTitle: custom, extraKeywords: [custom], home: home)
        }
    }

    // MARK: iTerm2

    static let iterm = ScriptConfig(
        id: "iterm", displayName: "iTerm2", bundleID: "com.googlecode.iterm2",
        // 4 Apple events, from iTerm2's documented window > tab > current session classes.
        listScript: """
            tell application id "com.googlecode.iterm2"
                set ids to id of every window
                set ttys to tty of current session of every tab of every window
                set names to name of current session of every tab of every window
                set sessions to id of current session of every tab of every window
                return {ids, ttys, names, sessions}
            end tell
            """,
        parse: { parseITerm($0, info: TTYProcesses.foreground(tty:)) },
        activateScript: { key in
            guard let (w, i) = intKey(key) else { return nil }
            return """
                tell application id "com.googlecode.iterm2"
                    set w to first window whose id is \(w)
                    tell w to select
                    tell (tab \(i) of w) to select
                    activate
                end tell
                """
        },
        closeScript: { key in
            guard let (w, i) = intKey(key) else { return nil }
            return """
                tell application id "com.googlecode.iterm2"
                    tell (first window whose id is \(w)) to close (tab \(i))
                end tell
                """
        })

    static func parseITerm(
        _ d: NSAppleEventDescriptor, info: (String) -> TTYInfo?, home: String = NSHomeDirectory()
    ) -> [Item] {
        tabRows(d, perTab: 3, perWindow: 0).map { r in
            let tty = r.cells[0]?.text ?? ""
            let name = r.cells[1]?.text ?? ""
            return terminalItem(
                source: "iterm", app: "iTerm2", bundleID: "com.googlecode.iterm2", key: r.key,
                info: tty.isEmpty ? nil : info(tty), fallbackTitle: name, extraKeywords: [name], home: home)
        }
    }

    // MARK: Ghostty (1.3+, documented AppleScript dictionary; windows, tabs, terminals)

    static let ghostty = ScriptConfig(
        id: "ghostty", displayName: "Ghostty", bundleID: "com.mitchellh.ghostty",
        // 4 Apple events. Window ids are strings here; the key is "<windowId>:<tabIndex>".
        listScript: """
            tell application id "com.mitchellh.ghostty"
                set ids to id of every window
                set names to name of every tab of every window
                set cwds to working directory of focused terminal of every tab of every window
                set sels to selected of every tab of every window
                return {ids, names, cwds, sels}
            end tell
            """,
        parse: { parseGhostty($0) },
        activateScript: { key in
            guard let (w, i) = stringKey(key) else { return nil }
            return """
                tell application id "com.mitchellh.ghostty"
                    set w to first window whose id is \(quoted(w))
                    select tab (tab \(i) of w)
                    activate window w
                    activate
                end tell
                """
        },
        closeScript: { key in
            guard let (w, i) = stringKey(key) else { return nil }
            return """
                tell application id "com.mitchellh.ghostty"
                    close tab (tab \(i) of (first window whose id is \(quoted(w))))
                end tell
                """
        })

    static func parseGhostty(_ d: NSAppleEventDescriptor, home: String = NSHomeDirectory()) -> [Item] {
        tabRows(d, perTab: 3, perWindow: 0).map { r in
            let name = r.cells[0]?.text ?? ""
            let cwd = r.cells[1]?.text.flatMap { $0.isEmpty ? nil : $0 }
            let shown = cwd.map { TTYTitle.abbreviate($0, home: home) }
            var keywords = ["ghostty", "terminal"]
            if let base = cwd.map({ ($0 as NSString).lastPathComponent }), !base.isEmpty { keywords.append(base) }
            return Item(
                id: ItemID(source: "ghostty", key: r.key), kind: .tab,
                title: name.isEmpty ? (shown ?? "Ghostty") : name,
                subtitle: [shown, "Ghostty"].compactMap { $0 }.joined(separator: " · "),
                keywords: keywords, isOpen: true, icon: .bundleID("com.mitchellh.ghostty"),
                bundleID: "com.mitchellh.ghostty")
        }
    }

    // MARK: Apple Notes

    static let notes = ScriptConfig(
        id: "notes", displayName: "Notes", bundleID: "com.apple.Notes",
        // Folder by folder (1 + 4 per folder Apple events). Bulk `every note` reads fail with
        // -1700 on some libraries, and a per-folder `try` keeps one unreadable folder from
        // blanking the rest.
        listScript: """
            tell application id "com.apple.Notes"
                set out to {}
                repeat with f in every folder
                    try
                        set fname to name of f
                        set ids to id of every note of f
                        set names to name of every note of f
                        try
                            set mods to modification date of every note of f
                        on error
                            set mods to {}
                        end try
                        set end of out to {fname, ids, names, mods}
                    end try
                end repeat
                return out
            end tell
            """,
        parse: { parseNotes($0) },
        activateScript: { key in
            guard !key.isEmpty else { return nil }
            return """
                tell application id "com.apple.Notes"
                    show note id \(quoted(key))
                    activate
                end tell
                """
        },
        keepsListWhenQuit: true, mayLaunchToActivate: true)

    /// `d` is a list of `{folder name, ids, names, modification dates}`, one per folder.
    static func parseNotes(_ d: NSAppleEventDescriptor) -> [Item] {
        guard d.numberOfItems > 0 else { return [] }
        var out: [Item] = []
        var seen = Set<String>()
        for f in 1...d.numberOfItems {
            guard let entry = d.atIndex(f), entry.numberOfItems == 4,
                let ids = entry.atIndex(2), let names = entry.atIndex(3), let mods = entry.atIndex(4),
                ids.numberOfItems > 0
            else { continue }
            let folder = entry.atIndex(1)?.text ?? ""
            if folder == "Recently Deleted" { continue }
            for i in 1...ids.numberOfItems {
                guard let id = ids.atIndex(i)?.text, !id.isEmpty, seen.insert(id).inserted else { continue }
                let name = names.atIndex(i)?.text ?? ""
                out.append(
                    Item(
                        id: ItemID(source: "notes", key: id), kind: .document,
                        title: name.isEmpty ? "New Note" : name,
                        subtitle: folder.isEmpty ? "Notes" : folder,
                        keywords: ["note", folder].filter { !$0.isEmpty },
                        lastUsed: mods.atIndex(i)?.dateValue, isOpen: false,
                        icon: .bundleID("com.apple.Notes"), bundleID: "com.apple.Notes"))
            }
        }
        return out
    }

    // MARK: Shared

    static func terminalItem(
        source: SourceID, app: String, bundleID: String, key: String, info: TTYInfo?,
        fallbackTitle: String, extraKeywords: [String], home: String
    ) -> Item {
        let d = TTYTitle.describe(info, appName: app, home: home)
        return Item(
            id: ItemID(source: source, key: key), kind: .tab,
            title: d.title ?? (fallbackTitle.isEmpty ? app : fallbackTitle),
            subtitle: d.subtitle,
            keywords: (d.keywords + extraKeywords).filter { !$0.isEmpty }, isOpen: true,
            icon: .bundleID(bundleID), bundleID: bundleID)
    }

    struct TabRow {
        var key: String
        var index: Int
        var cells: [NSAppleEventDescriptor?]
        var windowCells: [NSAppleEventDescriptor?]
    }

    /// Reads `{windowIds, perTab lists of lists..., perWindow lists...}` into one row per tab.
    static func tabRows(_ d: NSAppleEventDescriptor, perTab: Int, perWindow: Int) -> [TabRow] {
        guard d.numberOfItems == 1 + perTab + perWindow, let ids = d.atIndex(1), ids.numberOfItems > 0 else {
            return []
        }
        var out: [TabRow] = []
        for w in 1...ids.numberOfItems {
            guard let wid = ids.atIndex(w) else { continue }
            let windowId = wid.text ?? String(wid.int32Value)
            let lists = (0..<perTab).map { d.atIndex(2 + $0)?.atIndex(w) }
            let windowCells = (0..<perWindow).map { d.atIndex(2 + perTab + $0)?.atIndex(w) }
            let n = lists.first??.numberOfItems ?? 0
            guard n > 0 else { continue }
            for i in 1...n {
                out.append(
                    TabRow(
                        key: "\(windowId):\(i)", index: i, cells: lists.map { $0?.atIndex(i) },
                        windowCells: windowCells))
            }
        }
        return out
    }

    /// "<windowId>:<tabIndex>" with both numeric.
    static func intKey(_ key: String) -> (Int, Int)? {
        guard let (w, i) = stringKey(key), let wid = Int(w) else { return nil }
        return (wid, i)
    }

    /// Splits at the last colon; the window id is limited to safe characters.
    static func stringKey(_ key: String) -> (String, Int)? {
        guard let colon = key.lastIndex(of: ":"), let i = Int(key[key.index(after: colon)...]), i > 0 else {
            return nil
        }
        let w = String(key[..<colon])
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.:"))
        guard !w.isEmpty, w.unicodeScalars.allSatisfy(ok.contains) else { return nil }
        return (w, i)
    }

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

extension NSAppleEventDescriptor {
    /// Text, or nil for `missing value` and non-text results.
    var text: String? { descriptorType == typeNull ? nil : stringValue }
}
