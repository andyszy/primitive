import ChromeWire
import Darwin
import Foundation
import LightspeedCore
import Testing

@testable import ChromeSource

/// Stands in for Chrome: owns the two pipes that are the host's stdin and stdout, and runs the
/// real host relay in-process on a thread.
final class FakeChrome: @unchecked Sendable {
    private let stdin = Pipe()  // we write, the relay reads
    private let stdout = Pipe()  // the relay writes, we read
    let received: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let relayDone = DispatchSemaphore(value: 0)
    private var iterator: AsyncStream<Data>.AsyncIterator

    init(socketPath: String) {
        (received, continuation) = AsyncStream<Data>.makeStream()
        iterator = received.makeAsyncIterator()
        let relay = ChromeHostRelay(
            input: stdin.fileHandleForReading.fileDescriptor, output: stdout.fileHandleForWriting.fileDescriptor,
            configuration: .init(socketPath: socketPath, retryInterval: 0.05))
        let done = relayDone
        Thread {
            relay.run()
            done.signal()
        }.start()
        let readFD = stdout.fileHandleForReading.fileDescriptor
        let continuation = continuation
        Thread {
            var decoder = FrameDecoder()
            while let chunk = UnixSocket.readChunk(readFD) {
                for m in (try? decoder.append(chunk)) ?? [] { continuation.yield(m) }
            }
            continuation.finish()
        }.start()
    }

    func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try UnixSocket.writeAll(stdin.fileHandleForWriting.fileDescriptor, Frame.encode(data))
    }

    /// Next message from the host matching `predicate`, or nil after `seconds`.
    func next(within seconds: Double = 5, where predicate: @escaping ([String: Any]) -> Bool = { _ in true }) async
        -> [String: Any]?
    {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let box = UncheckedBox(iterator)
            let got = await withTaskGroup(of: Data?.self) { group in
                group.addTask { await box.value.next() }
                group.addTask {
                    try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            iterator = box.value
            guard let got else { return nil }
            if let obj = try? JSONSerialization.jsonObject(with: got) as? [String: Any], predicate(obj) { return obj }
        }
        return nil
    }

    /// Chrome closing the port: the host sees end of file and exits.
    func quit() -> Bool {
        try? stdin.fileHandleForWriting.close()
        return relayDone.wait(timeout: .now() + 5) == .success
    }

    static func snapshot(_ profile: String, label: String, tabs: [(Int, String, String)], activeTabId: Int? = nil) -> [String: Any] {
        [
            "type": "tabs", "v": 1, "profileInstanceId": profile, "profileLabel": label, "sentAt": 1,
            "focusedWindowId": 1, "lastFocusedWindowId": 1, "lastFocusedAt": 1000,
            "windows": [["windowId": 1, "focused": true, "type": "normal", "state": "normal", "incognito": false]],
            "tabs": tabs.enumerated().map { i, t in
                [
                    "tabId": t.0, "windowId": 1, "index": i, "title": t.1, "url": t.2, "favIconUrl": "https://icons.test/\(t.0).png",
                    "active": t.0 == (activeTabId ?? tabs.first?.0), "pinned": false, "audible": false, "incognito": false,
                    "lastAccessed": 1_800_000_000_000.0,
                ] as [String: Any]
            },
        ]
    }
}

final class UncheckedBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

func tempSocketPath() -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lsc-\(UUID().uuidString.prefix(8))")
    return dir.appendingPathComponent("c.sock").path
}

/// Polls until `condition` holds or `seconds` pass.
func eventually(_ seconds: Double = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

@Suite(.serialized) struct EndToEndTests {
    func makeSource(_ path: String, timeout: Duration = .seconds(3)) -> ChromeSource {
        ChromeSource(configuration: .init(socketPath: path, appleScriptFallback: false, commandTimeout: timeout))
    }

    @Test func snapshotFlowsThroughTheHostAndCommandsComeBack() async throws {
        let path = tempSocketPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }

        // Chrome starts first; the app isn't listening yet, so the host buffers.
        let chrome = FakeChrome(socketPath: path)
        let status = await chrome.next { $0["type"] as? String == "hostStatus" }
        #expect(status?["appConnected"] as? Bool == false)
        try chrome.send(["type": "hello", "v": 1, "profileInstanceId": "p1", "profileLabel": "Work", "extensionVersion": "0.1.0"])
        try chrome.send(FakeChrome.snapshot("p1", label: "Work", tabs: [(1, "Old", "https://old.test/")]))
        try chrome.send(FakeChrome.snapshot("p1", label: "Work", tabs: [(5, "Docs", "https://docs.test/a"), (6, "Mail", "https://mail.test/")]))
        try chrome.send([
            "type": "history", "profileInstanceId": "p1",
            "items": [
                ["title": "Docs", "url": "https://docs.test/a", "lastVisitTime": 5.0, "visitCount": 1, "typedCount": 0],
                ["title": "Past", "url": "https://past.test/", "lastVisitTime": 4.0, "visitCount": 2, "typedCount": 1],
            ],
        ])
        try chrome.send(["type": "bookmarks", "profileInstanceId": "p1", "items": [["title": "BM", "url": "https://bm.test/"]]])

        // Now the app starts and the host replays the latest state.
        let source = makeSource(path)
        await source.start()
        #expect(await source.diagnostics().listenError == nil)
        var it = source.snapshots.makeAsyncIterator()
        #expect(await it.next() == [])  // prompt empty first snapshot
        #expect(await chrome.next { $0["type"] as? String == "hostStatus" && $0["appConnected"] as? Bool == true } != nil)

        #expect(await eventually { source.connectedProfiles.first?.historyCount == 2 && source.connectedProfiles.first?.bookmarkCount == 1 })
        var items: [Item] = []
        #expect(
            await eventually {
                if let next = await it.next() { items = next }
                return items.contains { $0.kind == .bookmark }
            })
        #expect(items.filter { $0.kind == .tab }.map(\.title) == ["Docs", "Mail"])  // latest snapshot only
        #expect(items.filter { $0.kind == .history }.map(\.title) == ["Past"])  // open URL dropped
        #expect(source.isConnected)
        #expect(source.connectedProfiles.map(\.label) == ["Work"])
        let docs = try #require(items.first { $0.title == "Docs" })
        #expect(source.faviconURL(for: docs) == URL(string: "https://icons.test/5.png"))
        let current = await source.currentTab()
        #expect(current?.title == "Docs" && current?.url == URL(string: "https://docs.test/a"))
        #expect(await source.diagnostics().millisToFirstTabSnapshot != nil)

        // A command goes app -> host -> Chrome; Chrome's reply comes back.
        let closed = Task { try await source.closeTab(docs) }
        let command = try #require(await chrome.next { $0["type"] as? String == "command" })
        #expect(command["name"] as? String == "closeTab")
        #expect(command["tabId"] as? Int == 5)
        try chrome.send(["type": "reply", "id": command["id"] as Any, "ok": true])
        try await closed.value

        // An error reply becomes a thrown error.
        let failing = Task { try await source.openTab(URL(string: "https://new.test/")!, active: false) }
        let open = try #require(await chrome.next { $0["type"] as? String == "command" })
        #expect(open["name"] as? String == "openTab" && open["url"] as? String == "https://new.test/" && open["active"] as? Bool == false)
        try chrome.send(["type": "reply", "id": open["id"] as Any, "ok": false, "error": "No tab with id: 5."])
        await #expect(throws: ChromeSourceError.extensionError("No tab with id: 5.")) { try await failing.value }

        // Chrome goes away: tabs disappear, history stays.
        #expect(chrome.quit())
        #expect(await eventually { !source.isConnected })
        #expect(
            await eventually {
                if let next = await it.next() { items = next }
                return !items.contains { $0.kind == .tab }
            })
        #expect(items.contains { $0.title == "Past" })
        await source.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func commandsTimeOutWhenChromeDoesNotAnswer() async throws {
        let path = tempSocketPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let source = makeSource(path, timeout: .milliseconds(300))
        await source.start()
        let chrome = FakeChrome(socketPath: path)
        try chrome.send(FakeChrome.snapshot("p", label: "Chrome", tabs: [(1, "A", "https://a.test/")]))
        #expect(await eventually { source.connectedProfiles.first?.tabCount == 1 })
        let item = Item(id: ItemID(source: .chrome, key: "p:1"), kind: .tab, title: "A")
        await #expect(throws: ChromeSourceError.timedOut) { try await source.closeTab(item) }
        #expect(chrome.quit())
        await source.stop()
    }

    @Test func twoProfilesGetBadgesAndLeaveIndependently() async throws {
        let path = tempSocketPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let source = makeSource(path)
        await source.start()
        let work = FakeChrome(socketPath: path)
        let home = FakeChrome(socketPath: path)
        try work.send(FakeChrome.snapshot("w", label: "Work", tabs: [(1, "W", "https://w.test/")]))
        try home.send(FakeChrome.snapshot("h", label: "Home", tabs: [(1, "H", "https://h.test/")]))
        #expect(await eventually { source.connectedProfiles.count == 2 })
        var it = source.snapshots.makeAsyncIterator()
        var items: [Item] = []
        #expect(
            await eventually {
                if let next = await it.next() { items = next }
                return items.count == 2
            })
        #expect(Set(items.compactMap(\.badge)) == ["Work", "Home"])
        #expect(home.quit())
        #expect(await eventually { source.connectedProfiles.map(\.label) == ["Work"] })
        #expect(
            await eventually {
                if let next = await it.next() { items = next }
                return items.map(\.title) == ["W"] && items[0].badge == nil
            })
        #expect(work.quit())
        await source.stop()
    }

    @Test func historyAndBookmarksOpenInTheProfileTheyCameFrom() async throws {
        let path = tempSocketPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let source = makeSource(path)
        await source.start()
        let work = FakeChrome(socketPath: path)
        let home = FakeChrome(socketPath: path)
        try work.send(FakeChrome.snapshot("w", label: "Work", tabs: [(1, "W", "https://w.test/")]))
        try work.send([
            "type": "history", "profileInstanceId": "w",
            "items": [["title": "Deck", "url": "https://deck.test/", "lastVisitTime": 5.0]],
        ])
        try work.send(["type": "bookmarks", "profileInstanceId": "w", "items": [["title": "BM", "url": "https://bm.test/"]]])
        // Home is the profile in front, so it would get the tab if the page's own profile were ignored.
        var front = FakeChrome.snapshot("h", label: "Home", tabs: [(1, "H", "https://h.test/")])
        front["lastFocusedAt"] = 9_999_999_999_999.0
        try home.send(front)
        #expect(await eventually { source.connectedProfiles.first?.label == "Home" && source.connectedProfiles.count == 2 })
        #expect(await eventually { source.connectedProfiles.contains { $0.label == "Work" && $0.historyCount == 1 && $0.bookmarkCount == 1 } })

        for key in ["h:https://deck.test/", "b:https://bm.test/"] {
            let item = Item(id: ItemID(source: .chrome, key: key), kind: key.hasPrefix("h") ? .history : .bookmark, title: "x")
            let opened = Task { try await source.perform(.activate, on: item) }
            let command = try #require(await work.next { $0["type"] as? String == "command" })
            #expect(command["name"] as? String == "openTab" && command["url"] as? String == String(key.dropFirst(2)))
            try work.send(["type": "reply", "id": command["id"] as Any, "ok": true])
            try await opened.value
        }
        #expect(await home.next(within: 0.3) { $0["type"] as? String == "command" } == nil)
        #expect(work.quit() && home.quit())
        await source.stop()
    }

    @Test func refusesToStealALiveSocket() async throws {
        let path = tempSocketPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let first = makeSource(path)
        await first.start()
        let second = makeSource(path)
        await second.start()
        #expect(await second.diagnostics().listenError != nil)
        await second.stop()
        await first.stop()
        // A stale file left behind is replaced.
        FileManager.default.createFile(atPath: path, contents: Data())
        let third = makeSource(path)
        await third.start()
        #expect(await third.diagnostics().listenError == nil)
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
        await third.stop()
    }
}
