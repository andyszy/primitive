import Foundation
import LightspeedCore
import SQLite3
import Testing

@testable import AgentAppSources

@Test func chatGPTRowsMapToSessions() {
    let rows: [SQLiteReader.Row] = [
        ["host_id": .text("local"), "thread_id": .text("t1"), "display_title": .text("Fix build"),
         "source_kind": .text("vscode"), "cwd": .text("/Users/me/code/x"), "git_branch": .text("main"),
         "source_recency_at": .real(1_796_600_780.2)],
        ["host_id": .text("h2"), "thread_id": .text("c1"), "display_title": .text("Recipe ideas"),
         "source_kind": .text("chatgpt"), "cwd": .null, "source_recency_at": .real(1_796_000_000)],
    ]
    let items = ChatGPTSessions.items(rows, home: "/Users/me")
    #expect(items.map(\.subtitle) == ["~/code/x", "ChatGPT"])
    #expect(items[1].keywords.contains("chat") && items[0].keywords.contains("codex"))
    #expect(ChatGPTSessions.openURL(items[0])?.absoluteString == "codex://threads/t1")
    #expect(ChatGPTSessions.openURL(items[1])?.absoluteString == "codex://threads/c1?hostId=h2")
    #expect(items.allSatisfy { $0.kind == .session && $0.bundleID == ChatGPTSessions.bundleID })
}

@Test func copilotRowsMapToSessions() {
    let rows: [SQLiteReader.Row] = [
        ["ws_id": .text("w1"), "session_id": .text("s1"), "title": .text("Add login"), "subtitle": .text("api"),
         "branch": .text("feat"), "session_type": .text("project"), "last_activity": .text("2026-11-13T23:52:15.445Z"),
         "is_running": .int(1)],
        ["ws_id": .null, "session_id": .text("s2"), "title": .text("Quick q"), "subtitle": .null,
         "session_type": .text("general_chat"), "last_activity": .text("2026-11-12T10:00:00Z"), "is_running": .int(0)],
        ["ws_id": .null, "session_id": .text("s3"), "title": .null, "session_type": .text("general_chat")],
    ]
    let items = CopilotSessions.items(rows)
    #expect(items.count == 2)
    #expect(items[0].status == .running && items[0].subtitle == "api" && items[0].lastUsed != nil)
    #expect(items[1].subtitle == "Copilot chat" && items[1].lastUsed != nil)
    #expect(CopilotSessions.openURL(items[0])?.absoluteString == "ghapp://sessions/w1")
    #expect(CopilotSessions.openURL(items[1])?.absoluteString == "ghapp://sessions/s2")
}

@Test func readsTheRealStoresIfPresent() throws {
    // Smoke test on this Mac's own stores: counts only, never titles.
    let home = NSHomeDirectory()
    if FileManager.default.fileExists(atPath: home + "/.codex/sqlite/codex.db") {
        let n = try ChatGPTSessions.config().load().count
        #expect(n >= 0)
        print("chatgpt sessions: \(n)")
    }
    if FileManager.default.fileExists(atPath: home + "/.copilot/data.db") {
        let n = try CopilotSessions.config().load().count
        print("copilot sessions: \(n)")
    }
}

// MARK: - Document sources

private func scratchDir() throws -> String {
    let dir = NSTemporaryDirectory() + "lightspeed-test-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func makeDB(_ path: String, _ statements: [String]) {
    var db: OpaquePointer?
    sqlite3_open(path, &db)
    for s in statements { sqlite3_exec(db, s, nil, nil, nil) }
    sqlite3_close(db)
}

@Test func editorRecentListKeepsLocalFoldersAndWorkspaces() throws {
    let json = """
        {"entries": [
          {"folderUri": "file:///Users/me/code/my%20app"},
          {"fileUri": "file:///Users/me/notes.txt"},
          {"folderUri": "vscode-remote://ssh-remote%2Bbox/home/me/x"},
          {"workspace": {"id": "1", "configPath": "file:///Users/me/work/team.code-workspace"}},
          {"folderUri": "file:///Users/me/gone"},
          {"folderUri": "file:///Users/me/code/my%20app"}
        ]}
        """
    let recents = try #require(EditorRecents.parseList(Data(json.utf8)))
    #expect(recents.map(\.path) == [
        "/Users/me/code/my app", "/Users/me/work/team.code-workspace", "/Users/me/gone", "/Users/me/code/my app",
    ])
    let items = RecentFolderItems.items(
        recents, source: .cursor, appName: "Cursor", bundleID: "b", home: "/Users/me", exists: { p, _ in !p.hasSuffix("gone") })
    #expect(items.map(\.title) == ["my app", "team"])
    #expect(items.map(\.subtitle) == ["~/code", "~/work"])
    #expect(items[1].keywords == ["cursor", "workspace", "~/work/team.code-workspace"])
    #expect(items.allSatisfy { $0.kind == .document && !$0.isOpen && $0.lastUsed == nil && $0.bundleID == "b" })
    #expect(RecentFolderItems.openURL(items[0])?.path == "/Users/me/code/my app")
}

@Test func editorMenubarFallbackReadsOpenRecent() throws {
    let json = """
        {"lastKnownMenubarData": {"menus": {"File": {"items": [{"id": "x", "label": "Open Recent", "submenu": {"items": [
          {"id": "openRecentFolder", "uri": {"scheme": "file", "path": "/Users/me/a"}},
          {"id": "openRecentFile", "uri": {"scheme": "file", "path": "/Users/me/f.txt"}},
          {"id": "openRecentFolder", "uri": {"scheme": "vscode-remote", "path": "/r"}},
          {"id": "openRecentWorkspace", "uri": {"scheme": "file", "path": "/Users/me/w.code-workspace"}}
        ]}}]}}}}
        """
    let recents = try #require(EditorRecents.parseMenubar(Data(json.utf8)))
    #expect(recents == [RecentPath(path: "/Users/me/a", isWorkspace: false), RecentPath(path: "/Users/me/w.code-workspace", isWorkspace: true)])
}

@Test func editorConfigReadsAStateDatabaseAndOpensWithItsApp() throws {
    let home = try scratchDir()
    defer { try? FileManager.default.removeItem(atPath: home) }
    let project = home + "/proj"
    try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
    let storage = home + "/Library/Application Support/Cursor/User/globalStorage"
    try FileManager.default.createDirectory(atPath: storage, withIntermediateDirectories: true)
    let value = "{\"entries\": [{\"folderUri\": \"file://\(project)\"}, {\"folderUri\": \"file://\(home)/missing\"}]}"
    makeDB(storage + "/state.vscdb", [
        "CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB)",
        "INSERT INTO ItemTable VALUES ('history.recentlyOpenedPathsList', '\(value.replacingOccurrences(of: "'", with: "''"))')",
    ])
    let config = EditorRecents.config(EditorRecents.cursor, home: home)
    #expect(config.openWithApp && config.watchPaths == [storage])
    let items = try config.load()
    #expect(items.map(\.title) == ["proj"])
    // Nothing installed: an empty list, no error.
    #expect(try EditorRecents.config(EditorRecents.vscode, home: home).load().isEmpty)
}

@Test func zedReaderToleratesBothSchemas() throws {
    let a = try scratchDir()
    defer { try? FileManager.default.removeItem(atPath: a) }
    let one = a + "/one", two = a + "/two"
    for d in [one, two] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
    let file = a + "/f.txt"
    FileManager.default.createFile(atPath: file, contents: Data())
    try FileManager.default.createDirectory(atPath: a + "/db/0-stable", withIntermediateDirectories: true)
    makeDB(a + "/db/0-stable/db.sqlite", [
        "CREATE TABLE workspaces (workspace_id INTEGER PRIMARY KEY, paths TEXT, remote_connection_id INTEGER, timestamp TEXT)",
        "INSERT INTO workspaces VALUES (1, '\(one)', NULL, '2026-01-01 00:00:00')",
        "INSERT INTO workspaces VALUES (2, '\(file)\n\(two)', NULL, '2026-03-01 00:00:00')",
        "INSERT INTO workspaces VALUES (3, '/remote/x', 7, '2026-04-01 00:00:00')",
        "INSERT INTO workspaces VALUES (4, '\(a)/nope', NULL, '2026-05-01 00:00:00')",
        "INSERT INTO workspaces VALUES (5, NULL, NULL, '2026-06-01 00:00:00')",
    ])
    let dbs = ZedRecents.databases(in: a + "/db")
    #expect(dbs.count == 1)
    #expect(try ZedRecents.recents(in: dbs[0]).map(\.path) == [two, one])

    // Older layout: only `local_paths_array`, no timestamp or remote column.
    let legacy = a + "/legacy.sqlite"
    makeDB(legacy, [
        "CREATE TABLE workspaces (workspace_id INTEGER PRIMARY KEY, local_paths BLOB, local_paths_array TEXT)",
        "INSERT INTO workspaces VALUES (1, x'00', '\(one)')",
    ])
    #expect(try ZedRecents.recents(in: legacy).map(\.path) == [one])
    // Blob-only layout and a missing table give nothing.
    let blobOnly = a + "/blob.sqlite"
    makeDB(blobOnly, ["CREATE TABLE workspaces (workspace_id INTEGER PRIMARY KEY, local_paths BLOB)"])
    #expect(try ZedRecents.recents(in: blobOnly).isEmpty)
    #expect(try ZedRecents.config(home: a + "/nohome").load().isEmpty)
}

@Test func obsidianNotesSkipDotFoldersAndOpenByPath() throws {
    let root = try scratchDir()
    defer { try? FileManager.default.removeItem(atPath: root) }
    let vault = root + "/My Vault"
    let fm = FileManager.default
    for d in ["", "/Projects", "/.obsidian", "/.trash", "/.git"] { try fm.createDirectory(atPath: vault + d, withIntermediateDirectories: true) }
    for f in ["/Top.md", "/Projects/Plan & Notes.md", "/.obsidian/hidden.md", "/.trash/old.md", "/.git/x.md", "/pic.png"] {
        fm.createFile(atPath: vault + f, contents: Data("x".utf8))
    }
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: vault + "/Top.md")
    let items = ObsidianNotes.notes(inVault: vault, home: root)
    #expect(items.map(\.title) == ["Plan & Notes", "Top"])
    #expect(items.map(\.subtitle) == ["My Vault / Projects", "My Vault"])
    #expect(items[1].lastUsed == Date(timeIntervalSince1970: 1_000))
    #expect(items[0].keywords == ["obsidian", "note", "My Vault"] && items[0].kind == .document)
    #expect(ObsidianNotes.notes(inVault: vault, home: root, cap: 1).count == 1)
    let url = try #require(ObsidianNotes.openURL(items[0])).absoluteString
    #expect(url.hasPrefix("obsidian://open?path=") && url.hasSuffix("My%20Vault/Projects/Plan%20%26%20Notes.md"))

    let config = root + "/obsidian.json"
    let json = "{\"vaults\": {\"a\": {\"path\": \"\(vault)\", \"ts\": 2}, \"b\": {\"path\": \"\(root)/gone\", \"ts\": 3}}}"
    try json.write(toFile: config, atomically: true, encoding: .utf8)
    #expect(ObsidianNotes.vaultPaths(configFile: config) == [vault])
    #expect(ObsidianNotes.vaultPaths(configFile: root + "/none.json").isEmpty)
}

@Test func notionRowsMapToPages() {
    let rows: [SQLiteReader.Row] = [
        ["id": .text("aaaaaaaa-1111-2222-3333-bbbbbbbbbbbb"),
         "properties": .text(#"{"title": [["Weekly "], ["plan", [["b"]]], ["‣", [["p", "x"]]]]}"#),
         "last_edited_time": .real(1_762_285_812_724)],
        ["id": .text("cccccccc-1111-2222-3333-dddddddddddd"), "properties": .text(#"{"title": []}"#)],
        ["id": .text("eeeeeeee-1111-2222-3333-ffffffffffff"), "properties": .text(#"{"other": 1}"#)],
        ["id": .text("aaaaaaaa-1111-2222-3333-bbbbbbbbbbbb"), "properties": .text(#"{"title": [["Dup"]]}"#)],
    ]
    let items = NotionPages.items(rows)
    #expect(items.count == 1 && items[0].title == "Weekly plan" && items[0].subtitle == "Notion")
    #expect(items[0].lastUsed == Date(timeIntervalSince1970: 1_762_285_812.724))
    #expect(NotionPages.openURL(items[0])?.absoluteString == "notion://www.notion.so/aaaaaaaa111122223333bbbbbbbbbbbb")
}

@Test func notionSQLRunsAgainstTheRealSchema() throws {
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    makeDB(dir + "/n.db", [
        "CREATE TABLE block (id TEXT, type TEXT, properties TEXT, last_edited_time REAL, alive INTEGER, is_template INTEGER, moved_to_trash_time BIGINT)",
        "INSERT INTO block VALUES ('p1', 'page', '{\"title\": [[\"Live\"]]}', 2000, 1, 0, NULL)",
        "INSERT INTO block VALUES ('p2', 'page', '{\"title\": [[\"Dead\"]]}', 3000, 0, 0, NULL)",
        "INSERT INTO block VALUES ('p3', 'page', '{\"title\": [[\"Tpl\"]]}', 3000, 1, 1, NULL)",
        "INSERT INTO block VALUES ('p4', 'text', '{\"title\": [[\"Text\"]]}', 3000, 1, 0, NULL)",
        "INSERT INTO block VALUES ('p5', 'collection_view_page', '{\"title\": [[\"DB\"]]}', 1000, 1, NULL, 0)",
    ])
    #expect(try NotionPages.items(SQLiteReader.query(dir + "/n.db", NotionPages.sql)).map(\.title) == ["Live", "DB"])
    #expect(try NotionPages.config(home: dir + "/nohome").load().isEmpty)
}

@Test func documentSourcesReadTheRealStoresIfPresent() throws {
    // Smoke test on this Mac's own apps: counts only, never names or paths.
    for config in AppDocumentSources.configs() {
        do {
            print("\(config.id.rawValue) documents: \(try config.load().count)")
        } catch {
            print("\(config.id.rawValue) failed: \(error)")
            Issue.record("\(config.id.rawValue) failed: \(error)")
        }
    }
}
