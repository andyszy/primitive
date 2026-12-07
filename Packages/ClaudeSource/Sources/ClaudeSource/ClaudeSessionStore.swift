import Foundation

/// Where the Claude app keeps its session files. Every path is injectable so tests can point
/// the store at a fixture directory.
public struct ClaudeSessionStoreConfiguration: Sendable {
    /// `…/Claude/claude-code-sessions` (contains `<accountUuid>/<orgUuid>/local_*.json`).
    public var codeSessionsRoot: URL?
    /// `…/Claude/local-agent-mode-sessions` (Cowork; same layout).
    public var coworkSessionsRoot: URL?
    /// `~/.claude/sessions` (`<pid>.json` for each running CLI process).
    public var liveSessionsDirectory: URL?
    /// Limits the scan to one account's folder. Nil scans every account folder.
    public var accountUuid: String?
    /// Archived sessions are hidden unless this is true. A live process always shows its session.
    public var includeArchived: Bool
    /// Bytes read from the start of each session file.
    public var prefixLength: Int
    /// Parse uncached files on several threads.
    public var parallelReads: Bool

    public init(
        codeSessionsRoot: URL?,
        coworkSessionsRoot: URL?,
        liveSessionsDirectory: URL?,
        accountUuid: String? = nil,
        includeArchived: Bool = false,
        prefixLength: Int = 8192,
        parallelReads: Bool = true
    ) {
        self.codeSessionsRoot = codeSessionsRoot
        self.coworkSessionsRoot = coworkSessionsRoot
        self.liveSessionsDirectory = liveSessionsDirectory
        self.accountUuid = accountUuid
        self.includeArchived = includeArchived
        self.prefixLength = prefixLength
        self.parallelReads = parallelReads
    }

    /// The real locations on this Mac, scoped to the app's active account.
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        let support = home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
        return Self(
            codeSessionsRoot: support.appendingPathComponent("claude-code-sessions", isDirectory: true),
            coworkSessionsRoot: support.appendingPathComponent("local-agent-mode-sessions", isDirectory: true),
            liveSessionsDirectory: home.appendingPathComponent(".claude/sessions", isDirectory: true),
            accountUuid: ClaudeAppConfig.activeAccountUuid(
                configURL: support.appendingPathComponent("config.json"))
        )
    }
}

/// Reads the Claude app's config without keeping anything but the one key we need.
public enum ClaudeAppConfig {
    /// The `lastKnownAccountUuid` key of `config.json`. The file also holds a token cache;
    /// the parsed dictionary is dropped as soon as this key is read, and nothing is logged.
    public static func activeAccountUuid(configURL: URL) -> String? {
        guard let data = try? Data(contentsOf: configURL),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        guard let uuid = obj["lastKnownAccountUuid"] as? String, !uuid.isEmpty,
            !uuid.contains("/"), uuid != "..", uuid != "."
        else { return nil }
        return uuid
    }

    /// The Claude app's bundle identifier, read from its Info.plist.
    public static func bundleIdentifier(
        appURL: URL = URL(fileURLWithPath: "/Applications/Claude.app")
    ) -> String? {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
            let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return dict["CFBundleIdentifier"] as? String
    }
}

/// Everything the source needs at one moment.
public struct ClaudeSessionSnapshot: Sendable, Equatable {
    /// Visible sessions, newest first.
    public var sessions: [ClaudeSessionRecord]
    /// Live processes keyed by `hostSessionId` (`local_<uuid>`).
    public var live: [String: ClaudeLiveProcess]
    /// Session ids whose live process is idle and whose last turn ended asking the user for something.
    public var waiting: Set<String>
    /// Archived sessions left out of `sessions`.
    public var hiddenArchivedCount: Int

    public init(
        sessions: [ClaudeSessionRecord] = [],
        live: [String: ClaudeLiveProcess] = [:],
        waiting: Set<String> = [],
        hiddenArchivedCount: Int = 0
    ) {
        self.sessions = sessions
        self.live = live
        self.waiting = waiting
        self.hiddenArchivedCount = hiddenArchivedCount
    }
}

/// Counters for tests and the dump tool.
public struct ClaudeSessionStoreStats: Sendable, Equatable {
    /// Session files read (prefix reads).
    public var fileReads = 0
    /// Prefix reads that needed a full parse because a required key was past the prefix.
    public var fallbacks = 0
    /// Files skipped because their (mtime, size) was unchanged.
    public var cacheHits = 0
    /// Full reads of live idle sessions to look for a "waiting" signal.
    public var turnStateReads = 0
    public init() {}
}

/// Pure parsing layer: directory scanning, prefix parsing, caching and the live overlay.
/// Not thread-safe; own it from one actor or thread.
public final class ClaudeSessionStore {
    public let configuration: ClaudeSessionStoreConfiguration
    public private(set) var stats = ClaudeSessionStoreStats()

    private let isAlive: LiveProcessReader.IsAlive
    private var cache: [String: CachedFile] = [:]
    /// Tombstone file path → the id it deletes (`<uuid>`).
    private var tombstones: [String: String] = [:]
    private var live: [String: ClaudeLiveProcess] = [:]
    private var turnStates: [String: (stamp: FileStamp, state: TurnState?)] = [:]

    private struct CachedFile {
        var stamp: FileStamp
        var record: ClaudeSessionRecord?
    }

    struct TurnState: Equatable {
        var statusCategory: String?
        var summarizesUuid: String?
        var lastAssistantUuid: String?

        /// The last finished turn ended with a question or request for the user.
        var isWaitingForUser: Bool {
            statusCategory == "blocked" && summarizesUuid != nil && summarizesUuid == lastAssistantUuid
        }
    }

    public convenience init(configuration: ClaudeSessionStoreConfiguration) {
        self.init(configuration: configuration, isAlive: LiveProcessReader.defaultIsAlive)
    }

    init(configuration: ClaudeSessionStoreConfiguration, isAlive: @escaping LiveProcessReader.IsAlive) {
        // File-system events report real paths (/private/var/..., not /var/...), so resolve
        // the roots once and key everything off the resolved form.
        var resolved = configuration
        resolved.codeSessionsRoot = configuration.codeSessionsRoot?.resolvingSymlinksInPath()
        resolved.coworkSessionsRoot = configuration.coworkSessionsRoot?.resolvingSymlinksInPath()
        resolved.liveSessionsDirectory = configuration.liveSessionsDirectory?.resolvingSymlinksInPath()
        self.configuration = resolved
        self.isAlive = isAlive
    }

    /// The directories to watch for changes.
    public var watchedDirectories: [String] {
        var dirs = sessionRoots.map(\.path)
        if let live = configuration.liveSessionsDirectory?.path { dirs.append(live) }
        return dirs
    }

    public func kind(ofSessionId id: String) -> ClaudeSessionKind? {
        cache.values.lazy.compactMap(\.record).first { $0.sessionId == id }?.kind
    }

    // MARK: Loading

    /// Scans every directory. Files whose (mtime, size) are unchanged are not read again.
    @discardableResult
    public func load() -> ClaudeSessionSnapshot {
        rescanSessions()
        live = readLive()
        return makeSnapshot()
    }

    /// Updates only the given paths (from file-system events). Falls back to a full scan
    /// (still cached) when a path is a directory or otherwise unexpected.
    @discardableResult
    public func refresh(changedPaths: some Sequence<String>) -> ClaudeSessionSnapshot {
        var needsRescan = false
        var liveDirty = false
        var changedFiles: [(String, ClaudeSessionKind)] = []
        let liveDir = configuration.liveSessionsDirectory.map { $0.standardizedFileURL.path }

        for rawPath in changedPaths {
            let path = (rawPath as NSString).standardizingPath
            if let liveDir, path == liveDir || path.hasPrefix(liveDir + "/") {
                liveDirty = true
                continue
            }
            guard let kind = kind(forPath: path) else { continue }
            let name = (path as NSString).lastPathComponent
            if name.hasPrefix("local_"), name.hasSuffix(".json") {
                changedFiles.append((path, kind))
            } else if name.hasPrefix("deleted_") {
                if FileStamp.of(path: path) != nil {
                    tombstones[path] = String(name.dropFirst("deleted_".count))
                } else {
                    tombstones[path] = nil
                }
            } else if FileReading.isDirectory(path)
                || cache.keys.contains(where: { $0.hasPrefix(path + "/") })
            {
                needsRescan = true
            }
            // Anything else (temp files mid-rename, indexes) is ignored.
        }

        if needsRescan {
            rescanSessions()
        } else {
            for (path, kind) in changedFiles { update(path: path, kind: kind) }
        }
        if liveDirty || needsRescan { live = readLive() }
        return makeSnapshot()
    }

    // MARK: Session files

    private var sessionRoots: [URL] {
        var roots: [URL] = []
        for root in [configuration.codeSessionsRoot, configuration.coworkSessionsRoot].compactMap({ $0 }) {
            if let account = configuration.accountUuid {
                roots.append(root.appendingPathComponent(account, isDirectory: true).standardizedFileURL)
            } else {
                roots.append(root.standardizedFileURL)
            }
        }
        return roots
    }

    private func kind(forPath path: String) -> ClaudeSessionKind? {
        if let code = configuration.codeSessionsRoot?.standardizedFileURL.path, path.hasPrefix(code + "/") {
            return .code
        }
        if let cowork = configuration.coworkSessionsRoot?.standardizedFileURL.path, path.hasPrefix(cowork + "/") {
            return .cowork
        }
        return nil
    }

    /// `<root>/<account>/<org>/` directories for one kind.
    private func orgDirectories(root: URL) -> [String] {
        let accountDirs: [String]
        if let account = configuration.accountUuid {
            accountDirs = [root.appendingPathComponent(account).path]
        } else {
            accountDirs = FileReading.listDirectory(root.path).map { FileReading.join(root.path, $0) }
                .filter(FileReading.isDirectory)
        }
        return accountDirs.flatMap { account in
            FileReading.listDirectory(account).map { FileReading.join(account, $0) }
                .filter(FileReading.isDirectory)
        }
    }

    private func rescanSessions() {
        var seen: [String: FileStamp] = [:]
        var toRead: [(path: String, kind: ClaudeSessionKind)] = []
        var newTombstones: [String: String] = [:]

        let roots: [(URL, ClaudeSessionKind)] = [
            (configuration.codeSessionsRoot, ClaudeSessionKind.code),
            (configuration.coworkSessionsRoot, ClaudeSessionKind.cowork),
        ].compactMap { url, kind in url.map { ($0.standardizedFileURL, kind) } }

        for (root, kind) in roots {
            for org in orgDirectories(root: root) {
                for name in FileReading.listDirectory(org) {
                    let path = FileReading.join(org, name)
                    if name.hasPrefix("deleted_") {
                        newTombstones[path] = String(name.dropFirst("deleted_".count))
                        continue
                    }
                    guard name.hasPrefix("local_"), name.hasSuffix(".json") else { continue }
                    guard let stamp = FileStamp.of(path: path) else { continue }
                    seen[path] = stamp
                    if let cached = cache[path], cached.stamp == stamp {
                        stats.cacheHits += 1
                    } else {
                        toRead.append((path, kind))
                    }
                }
            }
        }

        tombstones = newTombstones
        cache = cache.filter { seen[$0.key] != nil }
        for outcome in parse(toRead) {
            cache[outcome.path] = CachedFile(stamp: outcome.stamp, record: outcome.record)
        }
    }

    private func update(path: String, kind: ClaudeSessionKind) {
        guard let stamp = FileStamp.of(path: path) else {
            cache[path] = nil
            turnStates[path] = nil
            return
        }
        if let cached = cache[path], cached.stamp == stamp {
            stats.cacheHits += 1
            return
        }
        for outcome in parse([(path, kind)]) {
            cache[outcome.path] = CachedFile(stamp: outcome.stamp, record: outcome.record)
        }
    }

    private struct ParseOutcome: Sendable {
        var path: String
        var stamp: FileStamp
        var record: ClaudeSessionRecord?
        var usedFallback: Bool
    }

    private func parse(_ files: [(path: String, kind: ClaudeSessionKind)]) -> [ParseOutcome] {
        let prefix = configuration.prefixLength
        var results = [ParseOutcome?](repeating: nil, count: files.count)
        if configuration.parallelReads, files.count > 16 {
            results.withUnsafeMutableBufferPointer { buffer in
                let out = UnsafeSendableBuffer(base: buffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: files.count) { i in
                    out.base[i] = Self.parseSessionFile(path: files[i].path, kind: files[i].kind, prefixLength: prefix)
                }
            }
        } else {
            for (i, file) in files.enumerated() {
                results[i] = Self.parseSessionFile(path: file.path, kind: file.kind, prefixLength: prefix)
            }
        }
        let outcomes = results.compactMap { $0 }
        stats.fileReads += outcomes.count
        stats.fallbacks += outcomes.filter(\.usedFallback).count
        return outcomes
    }

    /// Reads the prefix, scans it, and re-reads the whole file only when a required key is
    /// missing from a prefix that was cut short.
    private static func parseSessionFile(path: String, kind: ClaudeSessionKind, prefixLength: Int) -> ParseOutcome? {
        guard let (bytes, stamp) = FileReading.readPrefix(path: path, limit: prefixLength) else { return nil }
        let scan = PrefixScanner.scan(bytes, wanted: ClaudeSessionRecord.scannedKeys)
        var fields = scan.values
        var usedFallback = false
        let truncated = Int64(bytes.count) < stamp.size
        if truncated, !scan.complete,
            ClaudeSessionRecord.requiredKeys.contains(where: { fields[$0] == nil })
        {
            usedFallback = true
            if let (data, _) = FileReading.readAll(path: path),
                let full = FileReading.fullParse(data: data, keys: ClaudeSessionRecord.scannedKeys)
            {
                fields = full
            }
        }
        let record = ClaudeSessionRecord(kind: kind, path: path, fields: fields)
        return ParseOutcome(path: path, stamp: stamp, record: record, usedFallback: usedFallback)
    }

    // MARK: Live processes and turn state

    private func readLive() -> [String: ClaudeLiveProcess] {
        guard let dir = configuration.liveSessionsDirectory?.path else { return [:] }
        return LiveProcessReader.read(directory: dir, isAlive: isAlive)
    }

    private func turnState(path: String) -> TurnState? {
        guard let stamp = FileStamp.of(path: path) else { return nil }
        if let cached = turnStates[path], cached.stamp == stamp { return cached.state }
        stats.turnStateReads += 1
        var state: TurnState?
        if let (data, readStamp) = FileReading.readAll(path: path),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let summary = obj["postTurnSummary"] as? [String: Any]
            state = TurnState(
                statusCategory: summary?["status_category"] as? String,
                summarizesUuid: summary?["summarizes_uuid"] as? String,
                lastAssistantUuid: obj["lastAssistantUuid"] as? String
            )
            turnStates[path] = (readStamp, state)
        }
        return state
    }

    // MARK: Snapshot

    private func makeSnapshot() -> ClaudeSessionSnapshot {
        let deletedIds = Set(tombstones.values)
        var byId: [String: ClaudeSessionRecord] = [:]
        for case let record? in cache.values.map(\.record) {
            let uuid = record.sessionId.hasPrefix("local_") ? String(record.sessionId.dropFirst(6)) : record.sessionId
            if deletedIds.contains(uuid) || deletedIds.contains(record.sessionId) { continue }
            if let existing = byId[record.sessionId],
                (existing.lastUsed ?? .distantPast) >= (record.lastUsed ?? .distantPast)
            {
                continue
            }
            byId[record.sessionId] = record
        }

        var hidden = 0
        var sessions: [ClaudeSessionRecord] = []
        sessions.reserveCapacity(byId.count)
        for record in byId.values {
            if record.isArchived, !configuration.includeArchived, live[record.sessionId] == nil {
                hidden += 1
                continue
            }
            sessions.append(record)
        }
        sessions.sort { ($0.lastUsed ?? .distantPast, $0.sessionId) > ($1.lastUsed ?? .distantPast, $1.sessionId) }

        var waiting: Set<String> = []
        var livePaths: Set<String> = []
        for record in sessions {
            guard let process = live[record.sessionId] else { continue }
            livePaths.insert(record.path)
            if process.status == .idle, record.kind == .code,
                turnState(path: record.path)?.isWaitingForUser == true
            {
                waiting.insert(record.sessionId)
            }
        }
        turnStates = turnStates.filter { livePaths.contains($0.key) }

        return ClaudeSessionSnapshot(sessions: sessions, live: live, waiting: waiting, hiddenArchivedCount: hidden)
    }
}

/// Lets `concurrentPerform` write each result into its own slot.
private struct UnsafeSendableBuffer<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
}
