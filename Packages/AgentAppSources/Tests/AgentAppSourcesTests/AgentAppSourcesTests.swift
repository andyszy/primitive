import Foundation
import LightspeedCore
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
