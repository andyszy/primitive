import Darwin
import Foundation
import Testing

@testable import ClaudeSource

@Suite struct ClaudeSessionStoreTests {
    @Test func titledAndUntitledSessions() throws {
        let fx = try Fixture()
        try fx.writeSession("a", fields: Fixture.code("a", title: "Fix the thing"))
        try fx.writeSession("b", fields: Fixture.code("b", title: nil, last: 1_790_000_100_000))
        let snap = fx.store().load()
        #expect(snap.sessions.map(\.sessionId) == ["local_b", "local_a"])  // newest first
        #expect(snap.sessions[1].title == "Fix the thing")
        #expect(snap.sessions[0].title == nil)
    }

    @Test func archivedHiddenByDefaultAndIncludedOnRequest() throws {
        let fx = try Fixture()
        try fx.writeSession("a", fields: Fixture.code("a"))
        try fx.writeSession("z", fields: Fixture.code("z", archived: true))
        let hidden = fx.store().load()
        #expect(hidden.sessions.map(\.sessionId) == ["local_a"])
        #expect(hidden.hiddenArchivedCount == 1)
        let shown = fx.store(includeArchived: true).load()
        #expect(Set(shown.sessions.map(\.sessionId)) == ["local_a", "local_z"])
        #expect(shown.sessions.first { $0.sessionId == "local_z" }?.isArchived == true)
    }

    @Test func tombstonedSessionsAreSkipped() throws {
        let fx = try Fixture()
        try fx.writeSession("a", fields: Fixture.code("a"))
        try fx.writeSession("dead", fields: Fixture.code("dead"))
        try fx.writeTombstone("dead")
        let snap = fx.store().load()
        #expect(snap.sessions.map(\.sessionId) == ["local_a"])
    }

    @Test func truncatedPrefixNeedsNoFallback() throws {
        let fx = try Fixture()
        // Required fields up front, then 40 KB of other data that the 8 KB prefix cuts mid-string.
        try fx.writeSession("big", fields: Fixture.code("big", title: "Big one", branch: "main"), padding: 40_000)
        let store = fx.store()
        let snap = store.load()
        #expect(snap.sessions.count == 1)
        #expect(snap.sessions[0].title == "Big one")
        #expect(snap.sessions[0].branch == "main")
        #expect(store.stats.fallbacks == 0)
        #expect(store.stats.fileReads == 1)
    }

    @Test func requiredFieldBeyondThePrefixForcesAFullParse() throws {
        let fx = try Fixture()
        // sessionId first, then 20 KB, then everything else: lastActivityAt is past 8 KB.
        try fx.writeSession(
            "late", fields: Fixture.code("late", title: "Late fields", last: 1_790_000_500_000),
            padding: 20_000, paddingFirst: true)
        let store = fx.store()
        let snap = store.load()
        #expect(store.stats.fallbacks == 1)
        let rec = try #require(snap.sessions.first)
        #expect(rec.title == "Late fields")
        #expect(rec.lastActivityAt == Date(timeIntervalSince1970: 1_790_000_500))
        #expect(rec.cwd == "/Users/me/code/proj")
    }

    @Test func unchangedFilesAreNotReadAgain() throws {
        let fx = try Fixture()
        let a = try fx.writeSession("a", fields: Fixture.code("a"))
        try fx.writeSession("b", fields: Fixture.code("b"))
        let store = fx.store()
        store.load()
        #expect(store.stats.fileReads == 2)

        store.load()
        #expect(store.stats.fileReads == 2)
        #expect(store.stats.cacheHits == 2)

        store.refresh(changedPaths: [a.path])
        #expect(store.stats.fileReads == 2)
        #expect(store.stats.cacheHits == 3)

        // Same size, new mtime: read again.
        try fx.touch(a)
        store.refresh(changedPaths: [a.path])
        #expect(store.stats.fileReads == 3)
    }

    @Test func refreshPicksUpNewChangedDeletedAndTombstonedFiles() throws {
        let fx = try Fixture()
        let a = try fx.writeSession("a", fields: Fixture.code("a", title: "One"))
        let store = fx.store()
        #expect(store.load().sessions.count == 1)

        let b = try fx.writeSession("b", fields: Fixture.code("b", title: "Two"))
        #expect(store.refresh(changedPaths: [b.path]).sessions.count == 2)

        try fx.writeSession("a", fields: Fixture.code("a", title: "One, renamed"))
        try fx.touch(a)
        let renamed = store.refresh(changedPaths: [a.path])
        #expect(renamed.sessions.first { $0.sessionId == "local_a" }?.title == "One, renamed")

        try FileManager.default.removeItem(at: b)
        #expect(store.refresh(changedPaths: [b.path]).sessions.map(\.sessionId) == ["local_a"])

        try fx.writeTombstone("a")
        let tomb = fx.codeOrg.appendingPathComponent("deleted_a").path
        #expect(store.refresh(changedPaths: [tomb]).sessions.isEmpty)
    }

    @Test func newOrgDirectoryTriggersRescan() throws {
        let fx = try Fixture()
        let store = fx.store()
        #expect(store.load().sessions.isEmpty)
        let newOrg = fx.root.appendingPathComponent("code/\(Fixture.account)/org-new")
        try FileManager.default.createDirectory(at: newOrg, withIntermediateDirectories: true)
        try Data("{\(Fixture.code("n").joined(separator: ","))}".utf8)
            .write(to: newOrg.appendingPathComponent("local_n.json"))
        #expect(store.refresh(changedPaths: [newOrg.path]).sessions.map(\.sessionId) == ["local_n"])
    }

    @Test func otherAccountsAreIgnored() throws {
        let fx = try Fixture()
        try fx.writeSession("mine", fields: Fixture.code("mine"))
        let other = fx.root.appendingPathComponent("code/acct-other/org")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("{\(Fixture.code("theirs").joined(separator: ","))}".utf8)
            .write(to: other.appendingPathComponent("local_theirs.json"))
        #expect(fx.store().load().sessions.map(\.sessionId) == ["local_mine"])
    }

    @Test func liveOverlayDropsDeadPids() throws {
        let fx = try Fixture()
        try fx.writeSession("a", fields: Fixture.code("a"))
        try fx.writeSession("b", fields: Fixture.code("b"))
        try fx.writeLive(pid: getpid(), host: "local_a", status: "busy")
        try fx.writeLive(pid: 2_000_000_000, host: "local_b", status: "idle")  // no such process
        // A .key file beside them must be ignored.
        try Data("secret".utf8).write(to: fx.liveDir.appendingPathComponent("123.abc.key"))
        let snap = fx.store().load()
        #expect(Set(snap.live.keys) == ["local_a"])
        #expect(snap.live["local_a"]?.status == .busy)
    }

    @Test func liveProcessShowsAnArchivedSession() throws {
        let fx = try Fixture()
        try fx.writeSession("z", fields: Fixture.code("z", archived: true))
        try fx.writeLive(pid: 42, host: "local_z", status: "idle")
        let snap = fx.store(alive: [42]).load()
        #expect(snap.sessions.map(\.sessionId) == ["local_z"])
    }

    @Test func waitingNeedsAnIdleProcessAndACurrentBlockedSummary() throws {
        let fx = try Fixture()
        let summary = { (cat: String, uuid: String) in
            "\"postTurnSummary\": {\"status_category\": \"\(cat)\", \"status_detail\": \"\", \"needs_action\": \"\", \"summarizes_uuid\": \"\(uuid)\"}"
        }
        try fx.writeSession("w", fields: Fixture.code("w") + ["\"lastAssistantUuid\": \"u1\"", summary("blocked", "u1")], padding: 9000)
        try fx.writeSession("stale", fields: Fixture.code("stale") + ["\"lastAssistantUuid\": \"u2\"", summary("blocked", "u1")])
        try fx.writeSession("done", fields: Fixture.code("done") + ["\"lastAssistantUuid\": \"u3\"", summary("completed", "u3")])
        try fx.writeSession("busy", fields: Fixture.code("busy") + ["\"lastAssistantUuid\": \"u4\"", summary("blocked", "u4")])
        try fx.writeLive(pid: 1, host: "local_w", status: "idle")
        try fx.writeLive(pid: 2, host: "local_stale", status: "idle")
        try fx.writeLive(pid: 3, host: "local_done", status: "idle")
        try fx.writeLive(pid: 4, host: "local_busy", status: "busy")
        let store = fx.store(alive: [1, 2, 3, 4])
        let snap = store.load()
        #expect(snap.waiting == ["local_w"])
        #expect(store.stats.turnStateReads == 3)  // idle sessions only
        store.load()
        #expect(store.stats.turnStateReads == 3)  // cached
    }

    @Test func coworkSessionsAreRead() throws {
        let fx = try Fixture()
        try fx.writeSession(
            "c", cowork: true,
            fields: [
                "\"sessionId\": \"local_c\"", "\"processName\": \"p\"", "\"cwd\": \"/sessions/p\"",
                "\"userSelectedFolders\": [\"/Users/me/Documents/Taxes\"]", "\"createdAt\": 1",
                "\"lastActivityAt\": 2", "\"model\": \"m\"", "\"isArchived\": false", "\"title\": \"Cowork task\"",
                "\"systemPrompt\": \"\(String(repeating: "s", count: 10_000))\"",
            ])
        let snap = fx.store().load()
        let rec = try #require(snap.sessions.first)
        #expect(rec.kind == .cowork)
        #expect(rec.projectPath == "/Users/me/Documents/Taxes")
        #expect(rec.userSelectedFolders == ["/Users/me/Documents/Taxes"])
    }

    @Test func parallelAndSerialReadsAgree() throws {
        let fx = try Fixture()
        for i in 0..<60 {
            try fx.writeSession("s\(i)", fields: Fixture.code("s\(i)", title: "T\(i)", last: 1_790_000_000_000 + Int64(i)), padding: i * 300)
        }
        let serial = ClaudeSessionStore(configuration: fx.configuration(parallel: false)).load()
        let parallel = ClaudeSessionStore(configuration: fx.configuration(parallel: true)).load()
        #expect(serial == parallel)
        #expect(serial.sessions.count == 60)
    }

    @Test func accountUuidReadsOnlyThatKey() throws {
        let fx = try Fixture()
        let url = fx.root.appendingPathComponent("config.json")
        try Data(#"{"oauth:tokenCache": "do-not-read", "lastKnownAccountUuid": "abc-123", "other": {"x": 1}}"#.utf8)
            .write(to: url)
        #expect(ClaudeAppConfig.activeAccountUuid(configURL: url) == "abc-123")
        try Data(#"{"lastKnownAccountUuid": "../escape"}"#.utf8).write(to: url)
        #expect(ClaudeAppConfig.activeAccountUuid(configURL: url) == nil)
    }
}
