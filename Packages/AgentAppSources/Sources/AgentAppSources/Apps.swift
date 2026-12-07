import Foundation
import LightspeedCore

extension SourceID {
    public static let chatgpt: SourceID = "chatgpt"
    public static let copilot: SourceID = "copilot"
}

func tilde(_ path: String?, home: String) -> String? {
    guard let path, !path.isEmpty else { return nil }
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

// MARK: - ChatGPT (com.openai.codex)

/// The ChatGPT app's sidebar: Codex threads and ChatGPT chats, from its own catalog
/// (`~/.codex/sqlite/codex.db`, `local_thread_catalog`). Titles and times only; chat
/// content lives on OpenAI's servers.
public enum ChatGPTSessions {
    public static let bundleID = "com.openai.codex"

    public static let sql = """
        SELECT host_id, thread_id, display_title, source_kind, cwd, git_branch, source_recency_at, source_updated_at
        FROM local_thread_catalog
        WHERE missing_candidate = 0 AND IFNULL(display_title, '') <> ''
          AND IFNULL(thread_source, '') NOT IN ('ambient_suggestions', 'chatgpt_hidden')
        ORDER BY source_recency_at DESC
        """

    public static func config(home: String = NSHomeDirectory()) -> AgentAppConfig {
        let codex = home + "/.codex"
        return AgentAppConfig(
            id: .chatgpt, displayName: "ChatGPT", bundleID: bundleID,
            watchPaths: [codex + "/sqlite"],
            load: { try items(SQLiteReader.query(codex + "/sqlite/codex.db", sql), home: home) },
            openURL: openURL)
    }

    static func items(_ rows: [SQLiteReader.Row], home: String) -> [Item] {
        rows.compactMap { r in
            guard let thread = r["thread_id"]?.string, let host = r["host_id"]?.string,
                let title = r["display_title"]?.string
            else { return nil }
            let isChat = r["source_kind"]?.string == "chatgpt"
            let when = (r["source_recency_at"]?.double ?? r["source_updated_at"]?.double).map { Date(timeIntervalSince1970: $0) }
            return Item(
                id: ItemID(source: .chatgpt, key: host + "|" + thread),
                kind: .session,
                title: title,
                subtitle: isChat ? "ChatGPT" : (tilde(r["cwd"]?.string, home: home) ?? "Codex"),
                keywords: ["chatgpt", isChat ? "chat" : "codex"] + (r["git_branch"]?.string.map { [$0] } ?? []),
                lastUsed: when,
                icon: .bundleID(bundleID),
                bundleID: bundleID)
        }
    }

    /// `codex://threads/<id>`; chats (another host) carry `hostId`.
    public static func openURL(_ item: Item) -> URL? {
        let parts = item.id.key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        var c = URLComponents()
        c.scheme = "codex"
        c.host = "threads"
        c.path = "/" + parts[1]
        if parts[0] != "local" { c.queryItems = [URLQueryItem(name: "hostId", value: parts[0])] }
        return c.url
    }
}

// MARK: - GitHub Copilot (com.github.githubapp)

/// The Copilot app's sidebar: sessions with a workspace (code) plus quick chats, from
/// `~/.copilot/data.db`.
public enum CopilotSessions {
    public static let bundleID = "com.github.githubapp"

    public static let sql = """
        SELECT w.id AS ws_id, s.id AS session_id, COALESCE(NULLIF(s.title, ''), w.name) AS title,
               COALESCE(p.github_repo, p.name) AS subtitle, w.branch AS branch, s.session_type AS session_type,
               max(s.updated_at, w.updated_at) AS last_activity, s.is_running AS is_running
        FROM workspaces w JOIN sessions s ON s.id = w.session_id LEFT JOIN projects p ON p.id = w.project_id
        WHERE w.archived_at IS NULL AND s.archived_at IS NULL AND w.provisional = 0 AND s.provisional = 0
          AND NOT EXISTS (SELECT 1 FROM session_deletion_intents d WHERE d.session_id = s.id)
        UNION ALL
        SELECT NULL, s.id, s.title, NULL, NULL, s.session_type, s.updated_at, s.is_running
        FROM sessions s
        WHERE s.session_type = 'general_chat' AND s.archived_at IS NULL AND s.provisional = 0
          AND NOT EXISTS (SELECT 1 FROM session_deletion_intents d WHERE d.session_id = s.id)
          AND NOT EXISTS (SELECT 1 FROM chat_parent_links l WHERE l.session_id = s.id)
        ORDER BY last_activity DESC
        """

    public static func config(home: String = NSHomeDirectory()) -> AgentAppConfig {
        let dir = home + "/.copilot"
        return AgentAppConfig(
            id: .copilot, displayName: "Copilot", bundleID: bundleID,
            watchPaths: [dir],
            load: { try items(SQLiteReader.query(dir + "/data.db", sql)) },
            openURL: openURL)
    }

    static func items(_ rows: [SQLiteReader.Row]) -> [Item] {
        rows.compactMap { r in
            guard let session = r["session_id"]?.string, let title = r["title"]?.string, !title.isEmpty else { return nil }
            let isChat = r["session_type"]?.string == "general_chat"
            let ws = r["ws_id"]?.string
            let running = r["is_running"]?.int == 1
            var keywords = ["copilot", isChat ? "chat" : "code"]
            if let b = r["branch"]?.string, !b.isEmpty { keywords.append(b) }
            if running { keywords.append("running") }
            return Item(
                id: ItemID(source: .copilot, key: ws ?? session),
                kind: .session,
                title: title,
                subtitle: isChat ? "Copilot chat" : (r["subtitle"]?.string ?? "Copilot"),
                keywords: keywords,
                lastUsed: SQLiteReader.date(r["last_activity"]?.string),
                status: running ? .running : nil,
                isOpen: running,
                icon: .bundleID(bundleID),
                bundleID: bundleID)
        }
    }

    /// `ghapp://sessions/<workspace or session id>`.
    public static func openURL(_ item: Item) -> URL? { URL(string: "ghapp://sessions/" + item.id.key) }
}

/// Every source in this package (sessions and documents), for the app's composition.
public enum AgentAppSources {
    public static func all() -> [AgentAppSessionSource] {
        [AgentAppSessionSource(ChatGPTSessions.config()), AgentAppSessionSource(CopilotSessions.config())]
            + AppDocumentSources.configs().map { AgentAppSessionSource($0) }
    }
}
