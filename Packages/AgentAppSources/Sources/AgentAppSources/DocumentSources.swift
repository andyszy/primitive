import Foundation
import LightspeedCore

extension SourceID {
    public static let vscode: SourceID = "vscode"
    public static let cursor: SourceID = "cursor"
    public static let zed: SourceID = "zed"
    public static let obsidian: SourceID = "obsidian"
    public static let notion: SourceID = "notion"
}

/// Read-only sources of `.document` rows over other apps' local stores: recent folders in
/// editors, Obsidian notes, Notion pages. Each costs nothing when its app isn't installed.
public enum AppDocumentSources {
    public static func configs(home: String = NSHomeDirectory()) -> [AgentAppConfig] {
        [
            EditorRecents.config(EditorRecents.vscode, home: home), EditorRecents.config(EditorRecents.cursor, home: home),
            ZedRecents.config(home: home), ObsidianNotes.config(home: home), NotionPages.config(home: home),
        ]
    }
}

private func support(_ home: String) -> String { home + "/Library/Application Support" }

/// A local folder or `.code-workspace` an editor has open recently.
struct RecentPath: Equatable {
    var path: String
    var isWorkspace: Bool
}

/// Rows for recent folders, shared by VS Code, Cursor and Zed. Keeps the given order.
enum RecentFolderItems {
    static func items(
        _ recents: [RecentPath], source: SourceID, appName: String, bundleID: String, home: String,
        exists: (String, Bool) -> Bool = { path, isDir in
            var d: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue == isDir
        }
    ) -> [Item] {
        var seen = Set<String>()
        return recents.compactMap { r in
            guard seen.insert(r.path).inserted, exists(r.path, !r.isWorkspace) else { return nil }
            let url = URL(fileURLWithPath: r.path)
            let name = r.isWorkspace ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
            guard !name.isEmpty else { return nil }
            let full = tilde(r.path, home: home) ?? r.path
            let parent = tilde(url.deletingLastPathComponent().path, home: home)
            return Item(
                id: ItemID(source: source, key: r.path), kind: .document, title: name, subtitle: parent,
                keywords: [appName.lowercased(), r.isWorkspace ? "workspace" : "folder", full],
                isOpen: false, icon: .bundleID(bundleID), bundleID: bundleID)
        }
    }

    static func openURL(_ item: Item) -> URL? { URL(fileURLWithPath: item.id.key) }
}

// MARK: - VS Code and Cursor

/// Recent folders and workspaces of a VS Code-family editor, from
/// `User/globalStorage/state.vscdb` (`ItemTable`, key `history.recentlyOpenedPathsList`).
/// Newer VS Code builds no longer write that key; the File > Open Recent menu cache in
/// `storage.json` (`lastKnownMenubarData`, the ten latest) is the fallback.
public enum EditorRecents {
    public struct App: Sendable {
        public var id: SourceID
        public var name: String
        public var bundleID: String
        /// Folder under `~/Library/Application Support`.
        public var supportDir: String
    }

    public static let vscode = App(id: .vscode, name: "VS Code", bundleID: "com.microsoft.VSCode", supportDir: "Code")
    public static let cursor = App(
        id: .cursor, name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", supportDir: "Cursor")

    static let key = "history.recentlyOpenedPathsList"
    static let sql = "SELECT value FROM ItemTable WHERE key = '\(key)'"

    public static func config(_ app: App, home: String = NSHomeDirectory()) -> AgentAppConfig {
        let storage = support(home) + "/\(app.supportDir)/User/globalStorage"
        return AgentAppConfig(
            id: app.id, displayName: app.name, bundleID: app.bundleID, watchPaths: [storage],
            load: {
                var recents: [RecentPath]?
                if FileManager.default.fileExists(atPath: storage + "/state.vscdb"),
                    let value = try SQLiteReader.query(storage + "/state.vscdb", sql).first?["value"]?.string
                {
                    recents = parseList(Data(value.utf8))
                }
                if recents == nil, let data = FileManager.default.contents(atPath: storage + "/storage.json") {
                    recents = parseMenubar(data)
                }
                return RecentFolderItems.items(
                    recents ?? [], source: app.id, appName: app.name, bundleID: app.bundleID, home: home)
            },
            openURL: RecentFolderItems.openURL, openWithApp: true)
    }

    /// `{"entries": [{"folderUri": "file:///..."}, {"workspace": {"configPath": "file:///x.code-workspace"}}, {"fileUri": ...}]}`.
    static func parseList(_ data: Data) -> [RecentPath]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entries = root["entries"] as? [[String: Any]]
        else { return nil }
        return entries.compactMap { e in
            if let uri = e["folderUri"] as? String, let p = filePath(uri) { return RecentPath(path: p, isWorkspace: false) }
            if let ws = e["workspace"] as? [String: Any], let uri = ws["configPath"] as? String, let p = filePath(uri),
                p.hasSuffix(".code-workspace")
            { return RecentPath(path: p, isWorkspace: true) }
            return nil
        }
    }

    /// The Open Recent submenu: items with id `openRecentFolder` / `openRecentWorkspace` and a `uri` object.
    static func parseMenubar(_ data: Data) -> [RecentPath]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let menubar = root["lastKnownMenubarData"]
        else { return nil }
        var found: [RecentPath] = []
        func walk(_ node: Any) {
            if let d = node as? [String: Any] {
                if let id = d["id"] as? String, id == "openRecentFolder" || id == "openRecentWorkspace",
                    let uri = d["uri"] as? [String: Any], uri["scheme"] as? String == "file", let p = uri["path"] as? String
                {
                    if id == "openRecentFolder" { found.append(RecentPath(path: p, isWorkspace: false)) }
                    else if p.hasSuffix(".code-workspace") { found.append(RecentPath(path: p, isWorkspace: true)) }
                } else {
                    d.values.forEach(walk)
                }
            } else if let a = node as? [Any] {
                a.forEach(walk)
            }
        }
        walk(menubar)
        return found
    }

    /// Local `file://` URIs only; remote ones (`vscode-remote://`) have no folder here.
    static func filePath(_ uri: String) -> String? {
        guard uri.hasPrefix("file://"), let p = URL(string: uri)?.path, !p.isEmpty else { return nil }
        return p
    }
}

// MARK: - Zed

/// Recent local projects from Zed's workspace database
/// (`~/Library/Application Support/Zed/db/0-<channel>/db.sqlite`, table `workspaces`).
/// The paths column has moved over the years (`paths` text, earlier `local_paths_array`),
/// so the reader looks at the table's columns first. Several paths in one workspace are
/// newline-separated; the row shows the first folder.
public enum ZedRecents {
    public static let bundleID = "dev.zed.Zed"

    public static func config(home: String = NSHomeDirectory()) -> AgentAppConfig {
        let dir = support(home) + "/Zed"
        return AgentAppConfig(
            id: .zed, displayName: "Zed", bundleID: bundleID, watchPaths: [dir + "/db"],
            load: {
                let dbs = databases(in: dir + "/db")
                return RecentFolderItems.items(
                    try dbs.flatMap { try recents(in: $0) }, source: .zed, appName: "Zed", bundleID: bundleID, home: home)
            },
            openURL: RecentFolderItems.openURL, openWithApp: true)
    }

    /// `db/0-stable/db.sqlite` first, then other channels (`0-preview`, ...).
    static func databases(in db: String) -> [String] {
        let channels = ((try? FileManager.default.contentsOfDirectory(atPath: db)) ?? []).sorted {
            ($0 == "0-stable" ? "" : $0) < ($1 == "0-stable" ? "" : $1)
        }
        return channels.map { db + "/" + $0 + "/db.sqlite" }.filter { FileManager.default.fileExists(atPath: $0) }
    }

    static func recents(in path: String) throws -> [RecentPath] {
        let columns = Set(try SQLiteReader.query(path, "PRAGMA table_info(workspaces)").compactMap { $0["name"]?.string })
        guard let query = sql(columns: columns) else { return [] }
        return rows(try SQLiteReader.query(path, query))
    }

    /// Nil when the table has no text column of paths.
    static func sql(columns: Set<String>) -> String? {
        guard let col = ["paths", "local_paths_array"].first(where: columns.contains) else { return nil }
        var sql = "SELECT \(col) AS p FROM workspaces WHERE \(col) IS NOT NULL AND \(col) <> ''"
        if columns.contains("remote_connection_id") { sql += " AND remote_connection_id IS NULL" }
        if columns.contains("timestamp") { sql += " ORDER BY timestamp DESC" }
        return sql + " LIMIT 300"
    }

    /// The first existing folder of each workspace row; rows of files only are skipped.
    static func rows(_ rows: [SQLiteReader.Row]) -> [RecentPath] {
        rows.compactMap { r in
            guard let p = r["p"]?.string else { return nil }
            for path in p.split(separator: "\n").map(String.init) where path.hasPrefix("/") {
                var d: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &d), d.boolValue {
                    return RecentPath(path: path, isWorkspace: false)
                }
            }
            return nil
        }
    }
}

// MARK: - Obsidian

/// Notes in every vault Obsidian knows (`obsidian/obsidian.json`), newest first, capped per vault.
public enum ObsidianNotes {
    public static let bundleID = "md.obsidian"
    static let perVaultCap = 5000

    public static func config(home: String = NSHomeDirectory()) -> AgentAppConfig {
        let dir = support(home) + "/obsidian"
        let vaults = vaultPaths(configFile: dir + "/obsidian.json")
        return AgentAppConfig(
            id: .obsidian, displayName: "Obsidian", bundleID: bundleID, watchPaths: [dir] + vaults,
            load: { vaultPaths(configFile: dir + "/obsidian.json").flatMap { notes(inVault: $0, home: home) } },
            openURL: openURL,
            // The vault list, or a note (not Obsidian's caches or a vault's own settings).
            watchFilter: { $0.hasSuffix("/obsidian.json") || ($0.hasSuffix(".md") && !$0.contains("/.")) })
    }

    /// `{"vaults": {<id>: {"path": ..., "ts": ..., "open": ...}}}`, most recently added first.
    static func vaultPaths(configFile: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: configFile),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let vaults = root["vaults"] as? [String: [String: Any]]
        else { return [] }
        return vaults.values
            .sorted { ($0["ts"] as? Double ?? 0) > ($1["ts"] as? Double ?? 0) }
            .compactMap { $0["path"] as? String }
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Markdown files in a vault, skipping dot-folders (`.obsidian`, `.trash`, `.git`).
    static func notes(inVault vault: String, home: String, cap: Int = perVaultCap) -> [Item] {
        let root = URL(fileURLWithPath: vault).standardizedFileURL
        let vaultName = root.lastPathComponent
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var found: [(URL, Date?)] = []
        for case let url as URL in walker where url.pathExtension.lowercased() == "md" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile ?? true else { continue }
            found.append((url, values?.contentModificationDate))
        }
        found.sort { ($0.1 ?? .distantPast) > ($1.1 ?? .distantPast) }
        return found.prefix(cap).map { url, modified in
            let dir = url.deletingLastPathComponent().standardizedFileURL.path
            let inside = dir == root.path ? "" : String(dir.dropFirst(root.path.count + 1))
            return Item(
                id: ItemID(source: .obsidian, key: url.path), kind: .document,
                title: url.deletingPathExtension().lastPathComponent,
                subtitle: inside.isEmpty ? vaultName : vaultName + " / " + inside,
                keywords: ["obsidian", "note", vaultName], lastUsed: modified, isOpen: false,
                icon: .bundleID(bundleID), bundleID: bundleID)
        }
    }

    /// `obsidian://open?path=<percent-encoded absolute path>`.
    public static func openURL(_ item: Item) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        guard let path = item.id.key.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "obsidian://open?path=" + path)
    }
}

// MARK: - Notion

/// Pages from Notion's offline cache (`Notion/notion.db`, table `block`). Titles and edit times only.
public enum NotionPages {
    public static let bundleID = "notion.id"
    static let cap = 5000

    public static let sql = """
        SELECT id, properties, last_edited_time FROM block
        WHERE type IN ('page', 'collection_view_page') AND alive = 1 AND IFNULL(is_template, 0) = 0
          AND IFNULL(moved_to_trash_time, 0) = 0 AND properties IS NOT NULL
        ORDER BY last_edited_time DESC LIMIT \(cap * 2)
        """

    public static func config(home: String = NSHomeDirectory()) -> AgentAppConfig {
        let dir = support(home) + "/Notion"
        return AgentAppConfig(
            id: .notion, displayName: "Notion", bundleID: bundleID, watchPaths: [dir],
            load: {
                guard FileManager.default.fileExists(atPath: dir + "/notion.db") else { return [] }
                return items(try SQLiteReader.query(dir + "/notion.db", sql))
            },
            openURL: openURL,
            watchFilter: { $0.contains("/notion.db") })
    }

    static func items(_ rows: [SQLiteReader.Row]) -> [Item] {
        var seen = Set<String>()
        var out: [Item] = []
        for r in rows {
            guard out.count < cap, let id = r["id"]?.string, let props = r["properties"]?.string,
                let title = title(fromProperties: props), seen.insert(id).inserted
            else { continue }
            out.append(
                Item(
                    id: ItemID(source: .notion, key: id), kind: .document, title: title, subtitle: "Notion",
                    keywords: ["notion", "page"],
                    lastUsed: r["last_edited_time"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) },
                    isOpen: false, icon: .bundleID(bundleID), bundleID: bundleID))
        }
        return out
    }

    /// `{"title": [["text"], ["more", [["b"]]], ["‣", [["p", "<page id>"]]]]}`: joins the text runs, skips mention markers.
    static func title(fromProperties json: String) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
            let runs = root["title"] as? [[Any]]
        else { return nil }
        let text = runs.compactMap { $0.first as? String }.filter { $0 != "‣" }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// `notion://www.notion.so/<id without dashes>`.
    public static func openURL(_ item: Item) -> URL? {
        URL(string: "notion://www.notion.so/" + item.id.key.replacingOccurrences(of: "-", with: ""))
    }
}
