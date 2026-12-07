import Foundation
import LightspeedCore
import Testing

@testable import ClaudeSource

@Suite struct ItemMappingTests {
    let mapper = ClaudeItemMapper(homeDirectory: "/Users/me", icon: .bundleID("com.example.claude"))

    func record(
        _ id: String = "local_1", kind: ClaudeSessionKind = .code, title: String? = "Fix login",
        cwd: String? = "/Users/me/code/app/.claude/worktrees/x", originCwd: String? = "/Users/me/code/app",
        folders: [String] = [], model: String? = "claude-opus", branch: String? = "fix-login",
        archived: Bool = false, last: TimeInterval = 1000, focused: TimeInterval? = 2000
    ) -> ClaudeSessionRecord {
        ClaudeSessionRecord(
            kind: kind, sessionId: id, title: title, cwd: cwd, originCwd: originCwd,
            userSelectedFolders: folders, model: model, branch: branch, isArchived: archived,
            lastActivityAt: Date(timeIntervalSince1970: last),
            lastFocusedAt: focused.map { Date(timeIntervalSince1970: $0) }, path: "/x/\(id).json")
    }

    @Test func mapsACodeSession() {
        let item = mapper.item(for: record(), in: ClaudeSessionSnapshot())
        #expect(item.id == ItemID(source: .claude, key: "local_1"))
        #expect(item.kind == .session)
        #expect(item.title == "Fix login")
        #expect(item.subtitle == "~/code/app")  // originCwd preferred over the worktree cwd
        #expect(item.detail == "claude-opus · fix-login")
        #expect(item.keywords == ["app", "fix-login"])
        #expect(item.lastUsed == Date(timeIntervalSince1970: 2000))  // max(activity, focus)
        #expect(item.status == nil)
        #expect(item.isOpen == false)
        #expect(item.icon == .bundleID("com.example.claude"))
    }

    @Test func untitledFallsBackToTheFolderName() {
        let item = mapper.item(for: record(title: "  ", originCwd: nil, branch: nil), in: ClaudeSessionSnapshot())
        #expect(item.title == "x")
        #expect(item.subtitle == "~/code/app/.claude/worktrees/x")
        #expect(item.detail == "claude-opus")
    }

    @Test func pathsOutsideHomeAreLeftAlone() {
        #expect(mapper.abbreviate("/Users/meow/code") == "/Users/meow/code")
        #expect(mapper.abbreviate("/Users/me") == "~")
        #expect(mapper.abbreviate("/tmp/x") == "/tmp/x")
    }

    @Test func liveStatusMapsToRunningIdleAndWaiting() {
        let busy = ClaudeLiveProcess(pid: 1, hostSessionId: "local_1", status: .busy)
        let idle = ClaudeLiveProcess(pid: 2, hostSessionId: "local_2", status: .idle)
        let waiting = ClaudeLiveProcess(pid: 3, hostSessionId: "local_3", status: .idle)
        let snap = ClaudeSessionSnapshot(
            sessions: [record("local_1"), record("local_2"), record("local_3"), record("local_4")],
            live: ["local_1": busy, "local_2": idle, "local_3": waiting],
            waiting: ["local_3"])
        let items = mapper.items(from: snap)
        #expect(items.map(\.status) == [.running, .idle, .waiting, nil])
        #expect(items.map(\.isOpen) == [true, true, true, false])
        #expect(items[0].keywords.first == "running")
        #expect(items[1].keywords.first == "idle")
        #expect(items[2].keywords.first == "waiting")
    }

    @Test func mapsACoworkSession() {
        let r = record(
            kind: .cowork, title: "Sort receipts", cwd: "/sessions/vm-name", originCwd: nil,
            folders: ["/Users/me/Documents/Receipts"], branch: nil, focused: nil)
        let item = mapper.item(for: r, in: ClaudeSessionSnapshot())
        #expect(item.subtitle == "~/Documents/Receipts")
        #expect(item.keywords == ["cowork", "Receipts"])
        #expect(item.lastUsed == Date(timeIntervalSince1970: 1000))
    }

    @Test func coworkWithOnlyAVMPathHasNoSubtitle() {
        let r = record(kind: .cowork, title: nil, cwd: "/sessions/vm-name", originCwd: nil, branch: nil)
        let item = mapper.item(for: r, in: ClaudeSessionSnapshot())
        #expect(item.subtitle == nil)
        #expect(item.title == "Untitled session")
    }

    @Test func actionLinks() {
        #expect(
            ClaudeSource.url(for: .activate, sessionId: "local_abc", kind: .code)?.absoluteString
                == "claude://code/continue?session=local_abc")
        #expect(
            ClaudeSource.url(for: .revealInNativeNav, sessionId: "local_abc", kind: .code)?.absoluteString
                == "claude://claude.ai/epitaxy/local_abc")
        #expect(
            ClaudeSource.url(for: .activate, sessionId: "local_abc", kind: .code, isArchived: true)?.absoluteString
                == "claude://claude.ai/epitaxy/local_abc")
        #expect(
            ClaudeSource.url(for: .activate, sessionId: "local_abc", kind: .cowork)?.absoluteString
                == "claude://claude.ai/cowork/local_abc")
        #expect(ClaudeSource.url(for: .openStandalone, sessionId: "local_abc", kind: .code) == nil)
    }

    @Test func openStandaloneIsUnsupported() async throws {
        let fx = try Fixture()
        let source = ClaudeSource(configuration: fx.configuration())
        let item = mapper.item(for: record(), in: ClaudeSessionSnapshot())
        #expect(source.supportedActions(for: item) == [.activate, .revealInNativeNav])
        await #expect(throws: SourceError.unsupported(.openStandalone)) {
            try await source.perform(.openStandalone, on: item)
        }
    }
}
