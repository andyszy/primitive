// Prints counts only: never titles, URLs or ids.
//
//   chrome-source-dump                 listen, wait for the first tab snapshot (up to 10 s), print, exit
//   chrome-source-dump --watch         one line per published snapshot until interrupted
//   chrome-source-dump --applescript   no socket: one AppleScript read of Chrome's tabs, counts only
//   --socket <path>                    listen somewhere other than the app's socket
//
// The app and this tool can't listen on the same socket at once; quit Lightspeed first,
// or pass --socket.

import ChromeSource
import Foundation
import LightspeedCore

func fmt(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "n/a" }

func counts(_ items: [Item]) -> String {
    let tabs = items.count { $0.kind == .tab }
    let history = items.count { $0.kind == .history }
    let bookmarks = items.count { $0.kind == .bookmark }
    return "tabs \(tabs) history \(history) bookmarks \(bookmarks)"
}

nonisolated func run(arguments: [String]) async {
    if arguments.contains("--applescript") {
        let clock = ContinuousClock()
        let begin = clock.now
        do {
            let tabs = try await AppleScriptTabs.list()
            let windows = Set(tabs.map(\.windowId)).count
            print("applescript: windows \(windows) tabs \(tabs.count) in \(clock.now - begin)")
        } catch {
            print("applescript failed: \(error)")
        }
        return
    }

    var configuration = ChromeSourceConfiguration.standard()
    configuration.appleScriptFallback = false
    if let i = arguments.firstIndex(of: "--socket"), i + 1 < arguments.count {
        configuration.socketPath = arguments[i + 1]
    }
    let source = ChromeSource(configuration: configuration)
    await source.start()
    var diag = await source.diagnostics()
    if let error = diag.listenError {
        print("cannot listen: \(error)")
        exit(1)
    }
    print("listening; waiting for an extension (Chrome starts the host when the extension connects)")

    var iterator = source.snapshots.makeAsyncIterator()
    _ = await iterator.next()  // the empty first snapshot
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        diag = await source.diagnostics()
        if diag.millisToFirstTabSnapshot != nil { break }
        try? await Task.sleep(for: .milliseconds(50))
    }
    try? await Task.sleep(for: .milliseconds(300))  // let bookmarks and history land
    diag = await source.diagnostics()
    print("connections: \(diag.connections); connected profiles: \(diag.connectedProfiles)")
    for (n, p) in source.connectedProfiles.enumerated() {
        print("  profile \(n + 1): tabs \(p.tabCount) history \(p.historyCount) bookmarks \(p.bookmarkCount)")
    }
    print("items: tabs \(diag.tabs) history \(diag.history) bookmarks \(diag.bookmarks)")
    print("ms to first tab snapshot: \(fmt(diag.millisToFirstTabSnapshot))")
    print("messages \(diag.messagesReceived), bytes \(diag.bytesReceived), decode failures \(diag.decodeFailures)")

    if arguments.contains("--watch") {
        print("watching; Ctrl-C to stop")
        while let items = await iterator.next() {
            let d = await source.diagnostics()
            let stamp = ISO8601DateFormatter().string(from: Date())
            print("\(stamp) profiles \(d.connectedProfiles) \(counts(items)) messages \(d.messagesReceived)")
        }
    }
    await source.stop()
}

setvbuf(stdout, nil, _IOLBF, 0)
await run(arguments: Array(CommandLine.arguments.dropFirst()))
