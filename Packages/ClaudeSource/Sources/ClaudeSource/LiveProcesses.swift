import Darwin
import Foundation

/// A running Claude Code process, from `~/.claude/sessions/<pid>.json`.
public struct ClaudeLiveProcess: Sendable, Equatable {
    public enum Status: String, Sendable {
        case busy
        case idle
    }

    public var pid: Int32
    /// The CLI's own session id.
    public var sessionId: String?
    /// The desktop app's `local_<uuid>` id, which matches a session file.
    public var hostSessionId: String
    public var status: Status?
    public var updatedAt: Date?

    public init(pid: Int32, sessionId: String? = nil, hostSessionId: String, status: Status?, updatedAt: Date? = nil) {
        self.pid = pid
        self.sessionId = sessionId
        self.hostSessionId = hostSessionId
        self.status = status
        self.updatedAt = updatedAt
    }
}

enum LiveProcessReader {
    /// Signature of the liveness check, injectable for tests.
    typealias IsAlive = @Sendable (Int32) -> Bool

    static let defaultIsAlive: IsAlive = { pid in
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        // EPERM means the process exists but belongs to someone else.
        return errno == EPERM
    }

    /// Reads `<pid>.json` files only (never the `.key` files beside them), keeping the
    /// handful of fields we need. Dead pids are dropped. Keyed by `hostSessionId`.
    static func read(directory: String, isAlive: IsAlive) -> [String: ClaudeLiveProcess] {
        var out: [String: ClaudeLiveProcess] = [:]
        for name in FileReading.listDirectory(directory) where name.hasSuffix(".json") {
            let path = FileReading.join(directory, name)
            // Each file is under 1 KB; cap the read anyway.
            guard let (bytes, _) = FileReading.readPrefix(path: path, limit: 64 * 1024) else { continue }
            let fields = PrefixScanner.scan(
                bytes, wanted: ["pid", "sessionId", "hostSessionId", "status", "updatedAt"]
            ).values
            guard let pidValue = fields["pid"]?.number,
                let host = fields["hostSessionId"]?.string, !host.isEmpty
            else { continue }
            let pid = Int32(clamping: Int64(pidValue))
            guard isAlive(pid) else { continue }
            let process = ClaudeLiveProcess(
                pid: pid,
                sessionId: fields["sessionId"]?.string,
                hostSessionId: host,
                status: fields["status"]?.string.flatMap(ClaudeLiveProcess.Status.init(rawValue:)),
                updatedAt: fields["updatedAt"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) }
            )
            // Two processes on one session: keep the most recently updated.
            if let existing = out[host], (existing.updatedAt ?? .distantPast) > (process.updatedAt ?? .distantPast) {
                continue
            }
            out[host] = process
        }
        return out
    }
}
