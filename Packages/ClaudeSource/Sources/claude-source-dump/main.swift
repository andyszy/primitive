// Prints counts only: never titles, paths or ids.
//
//   claude-source-dump            one snapshot, then exit
//   claude-source-dump --watch    one line per snapshot until interrupted
//   --include-archived            show archived sessions too
//   --serial                      parse files on one thread (for timing comparisons)

import ClaudeSource
import Foundation
import LightspeedCore

func ms(_ d: Duration) -> String {
    let c = d.components
    return String(format: "%.1f", Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15)
}

func counts(_ items: [Item]) -> (running: Int, waiting: Int, idle: Int, none: Int, open: Int) {
    var r = (running: 0, waiting: 0, idle: 0, none: 0, open: 0)
    for item in items {
        switch item.status {
        case .running?: r.running += 1
        case .waiting?: r.waiting += 1
        case .idle?: r.idle += 1
        case nil: r.none += 1
        }
        if item.isOpen { r.open += 1 }
    }
    return r
}

nonisolated func run(arguments: Set<String>) async {
    var configuration = ClaudeSessionStoreConfiguration.standard()
    configuration.includeArchived = arguments.contains("--include-archived")
    configuration.parallelReads = !arguments.contains("--serial")
    let source = ClaudeSource(configuration: configuration)
    let clock = ContinuousClock()

    let begin = clock.now
    await source.start()
    var iterator = source.snapshots.makeAsyncIterator()
    guard let first = await iterator.next() else {
        print("no snapshot")
        exit(1)
    }
    let firstAt = clock.now - begin
    let diag = await source.diagnostics()
    let c = counts(first)
    let newestAge =
        first.compactMap(\.lastUsed).max().map { String(format: "%.0f", Date().timeIntervalSince($0)) } ?? "n/a"

    print("total: \(first.count)")
    print("status: running \(c.running), waiting \(c.waiting), idle \(c.idle), none \(c.none); open \(c.open)")
    print("titled: \(diag.titledSessions) of \(diag.visibleSessions); archived hidden: \(diag.hiddenArchived)")
    print("live processes: \(diag.liveProcesses)")
    print("newest lastUsed age: \(newestAge) s")
    print(
        "cold load: \(diag.coldLoadMillis.map { String(format: "%.1f", $0) } ?? "?") ms in store; "
            + "\(ms(firstAt)) ms from start() to first snapshot"
    )
    print(
        "files read: \(diag.store.fileReads), full-parse fallbacks: \(diag.store.fallbacks), "
            + "turn-state reads: \(diag.store.turnStateReads), parallel: \(configuration.parallelReads)"
    )

    if arguments.contains("--watch") {
        print("watching; Ctrl-C to stop")
        while let items = await iterator.next() {
            let c = counts(items)
            let d = await source.diagnostics()
            let stamp = ISO8601DateFormatter().string(from: Date())
            print(
                "\(stamp) total \(items.count) running \(c.running) waiting \(c.waiting) idle \(c.idle) "
                    + "refresh \(d.lastRefreshMillis.map { String(format: "%.1f", $0) } ?? "?") ms "
                    + "reads \(d.store.fileReads) cache-hits \(d.store.cacheHits)"
            )
        }
    }
    await source.stop()
}

setvbuf(stdout, nil, _IOLBF, 0)
await run(arguments: Set(CommandLine.arguments.dropFirst()))
