import Foundation

/// Which part of the Claude app a session belongs to.
public enum ClaudeSessionKind: String, Sendable, Codable {
    /// The Code tab (`claude-code-sessions`).
    case code
    /// Cowork (`local-agent-mode-sessions`).
    case cowork
}

/// The few fields Lightspeed needs from one session file. Never holds conversation content.
public struct ClaudeSessionRecord: Sendable, Equatable {
    public var kind: ClaudeSessionKind
    /// `local_<uuid>`; also the file name without `.json`.
    public var sessionId: String
    public var cliSessionId: String?
    public var title: String?
    public var titleSource: String?
    public var cwd: String?
    public var originCwd: String?
    /// Cowork only: folders the user attached.
    public var userSelectedFolders: [String]
    public var model: String?
    public var branch: String?
    public var isArchived: Bool
    /// Best effort: the app writes this key near the end of large files, past the prefix we read.
    public var isStarred: Bool?
    public var createdAt: Date?
    public var lastActivityAt: Date?
    public var lastFocusedAt: Date?
    /// The file this record came from.
    public var path: String

    public init(
        kind: ClaudeSessionKind,
        sessionId: String,
        cliSessionId: String? = nil,
        title: String? = nil,
        titleSource: String? = nil,
        cwd: String? = nil,
        originCwd: String? = nil,
        userSelectedFolders: [String] = [],
        model: String? = nil,
        branch: String? = nil,
        isArchived: Bool = false,
        isStarred: Bool? = nil,
        createdAt: Date? = nil,
        lastActivityAt: Date? = nil,
        lastFocusedAt: Date? = nil,
        path: String
    ) {
        self.kind = kind
        self.sessionId = sessionId
        self.cliSessionId = cliSessionId
        self.title = title
        self.titleSource = titleSource
        self.cwd = cwd
        self.originCwd = originCwd
        self.userSelectedFolders = userSelectedFolders
        self.model = model
        self.branch = branch
        self.isArchived = isArchived
        self.isStarred = isStarred
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.lastFocusedAt = lastFocusedAt
        self.path = path
    }

    /// The most recent of activity and focus.
    public var lastUsed: Date? {
        switch (lastActivityAt, lastFocusedAt) {
        case let (a?, f?): return max(a, f)
        case let (a?, nil): return a
        case let (nil, f?): return f
        case (nil, nil): return nil
        }
    }

    /// The project path to show: `originCwd` (the repo, not a worktree) first, then `cwd`,
    /// then Cowork's first attached folder. Paths inside the Cowork VM (`/sessions/...`) are dropped.
    public var projectPath: String? {
        let candidates: [String?] =
            kind == .cowork
            ? [userSelectedFolders.first, cwd]
            : [originCwd, cwd]
        for case let p? in candidates where !p.isEmpty {
            if kind == .cowork, p.hasPrefix("/sessions/") { continue }
            return p
        }
        return nil
    }

    /// The trimmed title, or nil when the session has none.
    public var nonEmptyTitle: String? {
        guard let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Field extraction

extension ClaudeSessionRecord {
    /// Top-level keys we decode. Everything else in the file is skipped unread.
    static let scannedKeys: Set<String> = [
        "sessionId", "cliSessionId", "title", "titleSource", "cwd", "originCwd",
        "userSelectedFolders", "model", "branch", "isArchived", "isStarred",
        "createdAt", "lastActivityAt", "lastFocusedAt",
    ]

    /// Keys whose absence from a truncated prefix triggers a full parse. All of these sit in
    /// the first ~3 KB of real files; `title`, `branch` and `lastFocusedAt` are legitimately
    /// absent from some sessions, so they don't force a re-read.
    static let requiredKeys: [String] = ["sessionId", "cwd", "isArchived", "lastActivityAt"]

    init?(kind: ClaudeSessionKind, path: String, fields f: [String: ScannedValue]) {
        guard let sessionId = f["sessionId"]?.string, !sessionId.isEmpty else { return nil }
        func date(_ key: String) -> Date? {
            guard let ms = f[key]?.number else { return nil }
            return Date(timeIntervalSince1970: ms / 1000)
        }
        self.init(
            kind: kind,
            sessionId: sessionId,
            cliSessionId: f["cliSessionId"]?.string,
            title: f["title"]?.string,
            titleSource: f["titleSource"]?.string,
            cwd: f["cwd"]?.string,
            originCwd: f["originCwd"]?.string,
            userSelectedFolders: f["userSelectedFolders"]?.strings ?? [],
            model: f["model"]?.string,
            branch: f["branch"]?.string,
            isArchived: f["isArchived"]?.bool ?? false,
            isStarred: f["isStarred"]?.bool,
            createdAt: date("createdAt"),
            lastActivityAt: date("lastActivityAt"),
            lastFocusedAt: date("lastFocusedAt"),
            path: path
        )
    }
}
