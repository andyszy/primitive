import Darwin
import Foundation
import LightspeedCore
import Testing

@testable import ClaudeSource

@Suite struct ClaudeSourceWatchTests {
    /// Waits for the next snapshot, or nil after `seconds`.
    func next(
        _ iterator: inout AsyncStream<[Item]>.AsyncIterator, within seconds: Double
    ) async -> [Item]? {
        let box = IteratorBox(iterator)
        let result = await withTaskGroup(of: [Item]?.self) { group in
            group.addTask { await box.next() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        iterator = box.iterator
        return result
    }

    @Test func publishesAFirstSnapshotThenFollowsFileChanges() async throws {
        let fx = try Fixture()
        try fx.writeSession("a", fields: Fixture.code("a", title: "First"))
        let source = ClaudeSource(
            configuration: fx.configuration(), homeDirectory: "/Users/me",
            appURL: URL(fileURLWithPath: "/nonexistent/Claude.app"), debounce: 0.05)
        await source.start()
        var it = source.snapshots.makeAsyncIterator()

        let first = try #require(await next(&it, within: 5))
        #expect(first.map(\.title) == ["First"])
        #expect(first[0].icon == .none)

        // Simulate the app's write: temp file, then rename into place.
        let tmp = fx.codeOrg.appendingPathComponent(".local_b.json.tmp")
        try Data("{\(Fixture.code("b", title: "Second", last: 1_790_000_900_000).joined(separator: ","))}".utf8)
            .write(to: tmp)
        try FileManager.default.moveItem(at: tmp, to: fx.codeOrg.appendingPathComponent("local_b.json"))
        let second = try #require(await next(&it, within: 5))
        #expect(second.map(\.title) == ["Second", "First"])

        try fx.writeLive(pid: getpid(), host: "local_a", status: "busy")
        let third = try #require(await next(&it, within: 5))
        #expect(third.first { $0.id.key == "local_a" }?.status == .running)

        let diag = await source.diagnostics()
        #expect(diag.store.fileReads == 2)  // each session file read exactly once
        await source.stop()
    }
}

/// Moves a non-Sendable iterator in and out of a child task. Used by one task at a time.
private final class IteratorBox: @unchecked Sendable {
    var iterator: AsyncStream<[Item]>.AsyncIterator
    init(_ iterator: AsyncStream<[Item]>.AsyncIterator) { self.iterator = iterator }
    func next() async -> [Item]? { await iterator.next() }
}
