import AppKit
import Foundation
import LightspeedCore
import Testing

@testable import ScriptedSources

// Hand-built Apple event lists: nothing here runs AppleScript.

func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
    let l = NSAppleEventDescriptor.list()
    for i in items { l.insert(i, at: 0) }
    return l
}
func s(_ v: String) -> NSAppleEventDescriptor { NSAppleEventDescriptor(string: v) }
func n(_ v: Int) -> NSAppleEventDescriptor { NSAppleEventDescriptor(int32: Int32(v)) }
func b(_ v: Bool) -> NSAppleEventDescriptor { NSAppleEventDescriptor(boolean: v) }
func strs(_ v: [String]) -> NSAppleEventDescriptor { list(v.map(s)) }

@Test func safariParsesTabsAndActive() {
    let d = list([
        list([n(10), n(20)]),
        list([strs(["Docs", ""]), strs(["Home"])]),
        list([strs(["https://example.com/a", "https://x.org/"]), strs(["https://home.test/"])]),
        list([n(2), n(1)]),
    ])
    let items = ScriptedSources.parseSafari(d)
    #expect(items.map(\.id.key) == ["10:1", "10:2", "20:1"])
    #expect(items[0].subtitle == "example.com" && items[0].keywords.isEmpty)
    #expect(items[1].keywords == ["active"] && items[1].title == "x.org")
    #expect(items[2].keywords == ["active"])
    #expect(items.allSatisfy { $0.kind == .tab && $0.isOpen && $0.bundleID == "com.apple.Safari" })
    #expect(items[0].icon == .favicon(pageURL: URL(string: "https://example.com/a")!))
}

@Test func safariBlankTabHasNoURL() {
    let d = list([list([n(1)]), list([strs(["Start Page"])]), list([list([NSAppleEventDescriptor.null()])]), list([n(1)])])
    let items = ScriptedSources.parseSafari(d)
    #expect(items.count == 1 && items[0].url == nil && items[0].icon == .bundleID("com.apple.Safari"))
}

@Test func emptyListsParseToNothing() {
    #expect(ScriptedSources.parseSafari(list([list([]), list([]), list([]), list([])])).isEmpty)
    #expect(ScriptedSources.parseSafari(list([])).isEmpty)
    #expect(ScriptedSources.parseNotes(list([])).isEmpty)
    #expect(ScriptedSources.parseNotes(list([list([s("Notes"), list([]), list([]), list([])])])).isEmpty)
}

@Test func ttyTitleLogic() {
    let home = "/Users/me"
    let shell = TTYInfo(pid: 1, name: "-zsh", cwd: "/Users/me/code/app")
    var d = TTYTitle.describe(shell, appName: "Terminal", home: home)
    #expect(d.title == "~/code/app" && d.subtitle == "Terminal")
    #expect(d.keywords == ["terminal", "app"])

    let vim = TTYInfo(pid: 2, name: "vim", cwd: "/Users/me")
    d = TTYTitle.describe(vim, appName: "Terminal", home: home)
    #expect(d.title == "vim" && d.subtitle == "~ · Terminal")
    #expect(d.keywords == ["terminal", "vim", "me"])

    d = TTYTitle.describe(TTYInfo(pid: 3, name: "login", cwd: nil), appName: "Terminal", home: home)
    #expect(d.title == nil && d.subtitle == "Terminal")
    #expect(TTYTitle.describe(nil, appName: "iTerm2").title == nil)
    #expect(TTYTitle.abbreviate("/Users/mean/x", home: home) == "/Users/mean/x")
}

@Test func terminalRowsUseProcessInfo() {
    let d = list([
        list([n(5)]),
        list([strs(["/dev/ttys001", "/dev/ttys002", "/dev/ttys009"])]),
        list([strs(["", "build", ""])]),
        list([list([b(false), b(true), b(false)])]),
    ])
    let items = ScriptedSources.parseTerminal(d, info: {
        switch $0 {
        case "/dev/ttys001": TTYInfo(pid: 1, name: "zsh", cwd: "/Users/me/code")
        case "/dev/ttys002": TTYInfo(pid: 2, name: "swift", cwd: "/tmp/p")
        default: nil
        }
    }, home: "/Users/me")
    #expect(items.map(\.id.key) == ["5:1", "5:2", "5:3"])
    #expect(items[0].title == "~/code" && items[1].title == "swift" && items[1].subtitle == "/tmp/p · Terminal")
    #expect(items[1].keywords.contains("build") && items[1].keywords.contains("p"))
    #expect(items[2].title == "Terminal")
}

@Test func itermFallsBackToSessionName() {
    let d = list([
        list([n(7)]),
        list([strs(["/dev/ttys004", "/dev/ttys005"])]),
        list([strs(["ssh host", "vim"])]),
        list([strs(["s1", "s2"])]),
    ])
    let items = ScriptedSources.parseITerm(d, info: { $0.hasSuffix("4") ? nil : TTYInfo(pid: 9, name: "node", cwd: "/x/y") })
    #expect(items[0].title == "ssh host" && items[0].bundleID == "com.googlecode.iterm2")
    #expect(items[1].title == "node" && items[1].id.key == "7:2" && items[1].id.source == "iterm")
}

@Test func ghosttyParsesStringWindowIds() {
    let d = list([
        list([s("win-1")]),
        list([strs(["claude", ""])]),
        list([strs(["/Users/me/code/x", ""])]),
        list([list([b(true), b(false)])]),
    ])
    let items = ScriptedSources.parseGhostty(d, home: "/Users/me")
    #expect(items.map(\.id.key) == ["win-1:1", "win-1:2"])
    #expect(items[0].title == "claude" && items[0].subtitle == "~/code/x · Ghostty" && items[0].keywords.contains("x"))
    #expect(items[1].title == "Ghostty")
}

@Test func notesParseSkipsDeletedAndKeepsFolder() {
    let date = Date(timeIntervalSince1970: 1_790_000_000)
    let dates = { (k: Int) in list(Array(repeating: NSAppleEventDescriptor(date: date), count: k)) }
    let d = list([
        list([s("Notes"), strs(["x-coredata://A/ICNote/p1"]), strs(["Groceries"]), dates(1)]),
        // A folder whose dates couldn't be read still lists its notes; a repeat id is dropped.
        list([s("Work"), strs(["x-coredata://A/ICNote/p2", "x-coredata://A/ICNote/p1"]), strs(["", "Dup"]), list([])]),
        list([s("Recently Deleted"), strs(["x-coredata://A/ICNote/p3"]), strs(["Old"]), dates(1)]),
        list([s("Broken")]),
    ])
    let items = ScriptedSources.parseNotes(d)
    #expect(items.count == 2)
    #expect(items[0].kind == .document && items[0].subtitle == "Notes" && items[0].keywords == ["note", "Notes"])
    #expect(items[0].lastUsed == date && !items[0].isOpen)
    #expect(items[1].title == "New Note" && items[1].subtitle == "Work" && items[1].lastUsed == nil)
    #expect(items[0].id.key == "x-coredata://A/ICNote/p1")
}

@Test func keysAndScripts() {
    #expect(ScriptedSources.intKey("12:3")! == (12, 3))
    #expect(ScriptedSources.intKey("x:3") == nil && ScriptedSources.intKey("12:0") == nil)
    #expect(ScriptedSources.stringKey("a\"b:1") == nil)
    #expect(ScriptedSources.safari.activateScript("bad") == nil)
    #expect(ScriptedSources.safari.closeScript!("4:2")!.contains("close tab 2 of (first window whose id is 4)"))
    #expect(ScriptedSources.terminal.closeScript!("4:2")!.contains("count of tabs of w) is 1"))
    #expect(ScriptedSources.notes.activateScript("x-coredata://a\"b")!.contains("\\\""))
    #expect(ScriptedSources.notes.closeScript == nil)
}

// MARK: Source behaviour with a fake environment

final class Fake: @unchecked Sendable {
    var running = true
    var now = Date(timeIntervalSince1970: 1000)
    var result: Result<[Item], ScriptError> = .success([])
    var lists = 0
    var scripts: [String] = []
    var logs: [String] = []

    func env() -> ScriptEnvironment {
        ScriptEnvironment(
            isRunning: { _ in self.running }, now: { self.now },
            list: { _ in self.lists += 1; return try self.result.get() },
            run: { _, script in self.scripts.append(script) },
            log: { self.logs.append($0) })
    }
}

func tab(_ key: String) -> Item {
    Item(id: ItemID(source: "safari", key: key), kind: .tab, title: key, isOpen: true)
}

/// Latest value already buffered, or nil.
func latest(_ source: ScriptedSource) async -> [Item]? {
    var it = source.snapshots.makeAsyncIterator()
    return await withTaskGroup(of: [Item]?.self) { g in
        g.addTask { await it.next() }
        g.addTask { try? await Task.sleep(for: .milliseconds(100)); return nil }
        let v = await g.next() ?? nil
        g.cancelAll()
        return v
    }
}

@Test func startYieldsEmptyThenRefreshPublishesOnlyChanges() async {
    let f = Fake()
    let src = ScriptedSource(ScriptedSources.safari, environment: f.env())
    await src.start()
    #expect(await latest(src) == [])
    f.result = .success([tab("1:1")])
    await src.refreshOnShow()
    #expect(await latest(src) == [tab("1:1")])
    await src.refreshOnShow()  // unchanged: nothing new buffered
    #expect(await latest(src) == nil)
    #expect(f.lists == 2)
}

@Test func notRunningPublishesEmptyWithoutAppleEvent() async {
    let f = Fake()
    let src = ScriptedSource(ScriptedSources.safari, environment: f.env())
    f.result = .success([tab("1:1")])
    await src.refreshOnShow()
    _ = await latest(src)
    f.running = false
    await src.refreshOnShow()
    #expect(await latest(src) == [])
    #expect(f.lists == 1)
}

@Test func notesKeepsLastListWhenQuitOrDenied() async {
    let f = Fake()
    let src = ScriptedSource(ScriptedSources.notes, environment: f.env())
    f.result = .success([tab("n1")])
    await src.refreshOnShow()
    _ = await latest(src)
    f.running = false
    await src.refreshOnShow()
    #expect(await latest(src) == nil && f.lists == 1)
    f.running = true
    f.result = .failure(.appleScript(-1743))
    await src.refreshOnShow()
    #expect(await latest(src) == nil)
}

@Test func permissionDeniedPublishesEmptyLogsOnceAndBacksOff() async {
    let f = Fake()
    let src = ScriptedSource(ScriptedSources.safari, environment: f.env())
    f.result = .success([tab("1:1")])
    await src.refreshOnShow()
    _ = await latest(src)
    f.result = .failure(.appleScript(-1744))
    await src.refreshOnShow()
    #expect(await latest(src) == [])
    #expect(f.logs.count == 1 && f.logs[0].contains("-1744"))
    f.now += 30
    await src.refreshOnShow()
    #expect(f.lists == 2)  // still backing off
    f.now += 31
    await src.refreshOnShow()
    #expect(f.lists == 3 && f.logs.count == 1)
}

@Test func performMapsErrorsAndRefreshesAfterClose() async throws {
    let f = Fake()
    let src = ScriptedSource(ScriptedSources.safari, environment: f.env())
    #expect(src.supportedActions(for: tab("1:1")) == [.activate, .close])
    #expect(ScriptedSource(ScriptedSources.notes, environment: f.env()).supportedActions(for: tab("x")) == [.activate])
    try await src.perform(.activate, on: tab("1:1"))
    #expect(f.scripts.count == 1 && f.lists == 0)
    try await src.perform(.close, on: tab("1:1"))
    #expect(f.scripts.count == 2 && f.lists == 1)
    await #expect(throws: SourceError.itemNotFound(tab("bad").id)) { try await src.perform(.activate, on: tab("bad")) }
    await #expect(throws: SourceError.unsupported(.openStandalone)) { try await src.perform(.openStandalone, on: tab("1:1")) }
    f.running = false
    await #expect(throws: SourceError.itemNotFound(tab("1:1").id)) { try await src.perform(.activate, on: tab("1:1")) }
}

@Test func concurrentRefreshReturnsAtOnce() async {
    let gate = AsyncStream<Void>.makeStream()
    let f = Fake()
    var env = f.env()
    env.list = { _ in
        f.lists += 1
        for await _ in gate.stream { break }
        return []
    }
    let src = ScriptedSource(ScriptedSources.safari, environment: env)
    let first = Task { await src.refreshOnShow() }
    try? await Task.sleep(for: .milliseconds(50))
    await src.refreshOnShow()  // returns without waiting
    #expect(f.lists == 1)
    gate.continuation.yield()
    await first.value
}

@Test func factoryOnlyBuildsInstalledApps() {
    #expect(ScriptedSources.all(installedOnly: false).map(\.id.rawValue) == ["safari", "terminal", "iterm", "notes", "ghostty"])
    #expect(ScriptedSources.all().count <= 5)
}

@Test func ttyProcessesSmokeOnOwnTTY() {
    // Counts only. Under `swift test` there may be no controlling tty.
    let ttys = ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []).filter { $0.hasPrefix("ttys") }
    let found = ttys.compactMap { TTYProcesses.foreground(tty: "/dev/" + $0) }
    print("ttys: \(ttys.count), with a foreground process: \(found.count), with cwd: \(found.filter { $0.cwd != nil }.count), shells: \(found.filter(\.isShell).count)")
    guard let name = ttyname(STDIN_FILENO) ?? ttyname(STDOUT_FILENO) ?? ttyname(STDERR_FILENO) else {
        print("no tty: skipped")
        return
    }
    let info = TTYProcesses.foreground(tty: String(cString: name))
    print("tty foreground found: \(info != nil), has cwd: \(info?.cwd != nil)")
    #expect(TTYProcesses.foreground(tty: "/dev/nonexistent") == nil)
}
