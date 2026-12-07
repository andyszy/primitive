import Foundation
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import Testing

@MainActor
@Suite struct PickStoreTests {
    let calendar = Item(id: ItemID(source: .chrome, key: "h:https://calendar.example.com/r"), kind: .history,
                        title: "Calendar", url: URL(string: "https://calendar.example.com/r"))

    func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("picks-\(UUID().uuidString)/picks.json")
    }

    @Test func roundTripsThroughTheFile() {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let now = Date()
        let store = PickStore(file: file)
        store.record(text: "cal", item: calendar, now: now)
        store.saveNow()
        let again = PickStore(file: file)
        #expect(again.memory == store.memory)
        #expect(again.scores(for: "c", now: now)[LearnKey.item(calendar)] == 0.5)
    }

    @Test func savesByItselfAfterAMoment() async throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = PickStore(file: file, saveDelay: .milliseconds(20))
        store.record(text: "cal", item: calendar)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(PickStore(file: file).memory == store.memory)
    }

    @Test func skipsSyntheticRowsAndEmptyText() {
        let store = PickStore(file: nil)
        let ask = Item(id: ItemID(source: .web, key: "ask"), kind: .web, title: "Ask Claude: cal")
        store.record(text: "cal", item: ask)
        store.record(text: "  ", item: calendar)
        #expect(store.memory.isEmpty)
    }

    @Test func aBrokenFileStartsEmpty() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        #expect(PickStore(file: file).memory.isEmpty)
    }
}
