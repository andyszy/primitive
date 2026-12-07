import Foundation

@testable import ClaudeSource

/// A throwaway copy of the Claude app's directory layout.
final class Fixture {
    static let account = "acct-0000"
    static let org = "org-0000"

    let root: URL
    let codeOrg: URL
    let coworkOrg: URL
    let liveDir: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-source-tests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        codeOrg = root.appendingPathComponent("code/\(Self.account)/\(Self.org)", isDirectory: true)
        coworkOrg = root.appendingPathComponent("cowork/\(Self.account)/\(Self.org)", isDirectory: true)
        liveDir = root.appendingPathComponent("live", isDirectory: true)
        for dir in [codeOrg, coworkOrg, liveDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func configuration(includeArchived: Bool = false, parallel: Bool = false) -> ClaudeSessionStoreConfiguration {
        ClaudeSessionStoreConfiguration(
            codeSessionsRoot: root.appendingPathComponent("code"),
            coworkSessionsRoot: root.appendingPathComponent("cowork"),
            liveSessionsDirectory: liveDir,
            accountUuid: Self.account,
            includeArchived: includeArchived,
            parallelReads: parallel
        )
    }

    func store(includeArchived: Bool = false, alive: Set<Int32>? = nil) -> ClaudeSessionStore {
        if let alive {
            return ClaudeSessionStore(configuration: configuration(includeArchived: includeArchived)) {
                alive.contains($0)
            }
        }
        return ClaudeSessionStore(configuration: configuration(includeArchived: includeArchived))
    }

    /// Writes a session file. `fields` are JSON fragments in order, e.g. `"\"title\": \"x\""`.
    @discardableResult
    func writeSession(
        _ uuid: String, cowork: Bool = false, fields: [String], padding: Int = 0, paddingFirst: Bool = false
    ) throws -> URL {
        var parts = fields
        if padding > 0 {
            let pad = "\"transcriptBlob\": \"\(String(repeating: "x", count: padding))\""
            if paddingFirst { parts.insert(pad, at: 1) } else { parts.append(pad) }
        }
        let json = "{" + parts.joined(separator: ", ") + "}"
        let url = (cowork ? coworkOrg : codeOrg).appendingPathComponent("local_\(uuid).json")
        try Data(json.utf8).write(to: url)
        return url
    }

    func writeTombstone(_ uuid: String) throws {
        try Data("{\"v\":1}".utf8).write(to: codeOrg.appendingPathComponent("deleted_\(uuid)"))
    }

    func writeLive(pid: Int32, host: String, status: String) throws {
        let json = """
            {"pid":\(pid),"sessionId":"cli-\(pid)","cwd":"/tmp","hostSessionId":"\(host)","name":"n","status":"\(status)","updatedAt":1790000000000}
            """
        try Data(json.utf8).write(to: liveDir.appendingPathComponent("\(pid).json"))
    }

    /// Standard Code-session fields.
    static func code(
        _ uuid: String, title: String? = "A title", cwd: String = "/Users/me/code/proj",
        originCwd: String? = nil, archived: Bool = false, last: Int64 = 1_790_000_000_000,
        focused: Int64? = nil, model: String = "claude-opus", branch: String? = nil
    ) -> [String] {
        var f = ["\"sessionId\": \"local_\(uuid)\"", "\"cliSessionId\": \"cli-\(uuid)\"", "\"cwd\": \"\(cwd)\""]
        if let originCwd { f.append("\"originCwd\": \"\(originCwd)\"") }
        f.append("\"createdAt\": 1789000000000")
        f.append("\"lastActivityAt\": \(last)")
        if let focused { f.append("\"lastFocusedAt\": \(focused)") }
        f.append("\"model\": \"\(model)\"")
        f.append("\"isArchived\": \(archived)")
        if let title { f.append("\"title\": \"\(title)\"") }
        if let branch { f.append("\"branch\": \"\(branch)\"") }
        return f
    }

    /// Bumps a file's mtime without changing its size or contents.
    func touch(_ url: URL, secondsAhead: TimeInterval = 5) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(secondsAhead)], ofItemAtPath: url.path)
    }
}
