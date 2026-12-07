import ChromeSource
import ChromeWire
import Darwin
import Foundation
import LightspeedAppLogic
import LightspeedCore

/// A debug channel for `lightspeed-ctl`: a Unix socket in Application Support (mode 0600, in a
/// 0700 folder) that accepts only connections from this user. Each connection sends one JSON
/// array of arguments and a newline, and gets plain text back. Output is ids, counts and
/// status only: never titles or URLs of the user's tabs.
final class ControlServer: @unchecked Sendable {
    static var defaultPath: String {
        NSHomeDirectory() + "/Library/Application Support/Lightspeed/control.sock"
    }

    let path: String
    private var listenFD: Int32 = -1
    private let handler: @Sendable ([String]) async -> String

    init(path: String = ControlServer.defaultPath, handler: @escaping @Sendable ([String]) async -> String) {
        self.path = path
        self.handler = handler
    }

    func start() {
        do {
            listenFD = try UnixSocket.listen(path: path, backlog: 4)
        } catch {
            Log.error("control socket: \(error)")
            return
        }
        let fd = listenFD
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 {
                    if errno == EINTR { continue }
                    return
                }
                var uid: uid_t = 0, gid: gid_t = 0
                guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else {
                    close(c)
                    continue
                }
                var one: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                serve(c)
            }
        }
    }

    func stop() {
        if listenFD >= 0 { close(listenFD) }
        listenFD = -1
        unlink(path)
    }

    private func serve(_ c: Int32) {
        var data = Data()
        while data.count < 64 * 1024, !data.contains(0x0A), let chunk = UnixSocket.readChunk(c) { data.append(chunk) }
        let line = data.split(separator: 0x0A).first.map { Data($0) } ?? Data()
        guard let args = (try? JSONSerialization.jsonObject(with: line)) as? [String] else {
            try? UnixSocket.writeAll(c, Data("error: bad request\n".utf8))
            close(c)
            return
        }
        let handler = self.handler
        Task {
            let out = await handler(args)
            try? UnixSocket.writeAll(c, Data((out.hasSuffix("\n") ? out : out + "\n").utf8))
            close(c)
        }
    }
}

/// The `chrome …` commands. Grouping, ungrouping and closing only touch tabs that
/// `chrome open` opened during this run of the app, so a slip can't move or close one of the
/// user's own tabs.
actor ControlCommands {
    private var opened: [Int: String] = [:]  // tab id -> profile id
    /// Looks up an item in the live catalog (for `dispatch test-tab`).
    private let findItem: @MainActor @Sendable (ItemID) -> Item?
    /// For `close-test`: a source's current items, and the ⌘⌫ close path.
    private let itemsOf: @MainActor @Sendable (SourceID) -> [Item]
    private let closeItem: @MainActor @Sendable (Item) async throws -> Void
    private let performItem: @MainActor @Sendable (ActionKind, Item) async throws -> Void
    private let refresh: @MainActor @Sendable () -> Void
    /// Pages `browser open` opened in this run (the only pages `close-test page` may close).
    private var openedPages: [String] = []

    init(
        findItem: @escaping @MainActor @Sendable (ItemID) -> Item?,
        itemsOf: @escaping @MainActor @Sendable (SourceID) -> [Item] = { _ in [] },
        closeItem: @escaping @MainActor @Sendable (Item) async throws -> Void = { _ in },
        performItem: @escaping @MainActor @Sendable (ActionKind, Item) async throws -> Void = { _, _ in },
        refresh: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.findItem = findItem
        self.itemsOf = itemsOf
        self.closeItem = closeItem
        self.performItem = performItem
        self.refresh = refresh
    }

    /// `close-test chrome <tabId> | page | finder-window`: runs the ⌘⌫ close on a test item
    /// only: a tab `chrome open` opened, a page `browser open` opened, or a Finder window on a
    /// folder named `lightspeed-close-test…`.
    private func closeTest(_ rest: [String]) async -> String {
        var target: Item?
        switch (rest.first, rest.count) {
        case ("chrome", 2):
            guard let tab = Int(rest[1]), let pid = opened[tab] else { return "error: not a tab `chrome open` opened in this run" }
            target = await findItem(ItemID(source: .chrome, key: "\(pid):\(tab)"))
            if target != nil { opened[tab] = nil }
        case ("page", 1):
            guard let page = openedPages.popLast() else { return "error: no page opened with `browser open` in this run" }
            target = await itemsOf("browser").first { $0.id.key == page }
        case ("finder-window", 1):
            // Only a Finder window on a folder named lightspeed-close-test*.
            target = await itemsOf(.windows).first { $0.bundleID == "com.apple.finder" && $0.title.hasPrefix("lightspeed-close-test") }
        case ("safari", 1):
            // Only a Safari tab on a URL that carries lightspeed-close-test (one you opened for this).
            target = await itemsOf("safari").first { $0.url?.absoluteString.contains("lightspeed-close-test") == true }
        case ("terminal", 1), ("iterm", 1), ("ghostty", 1):
            // Only a terminal tab whose working directory is a folder named lightspeed-close-test*.
            target = await itemsOf(SourceID(rawValue: rest[0])).first {
                $0.keywords.contains { $0.hasPrefix("lightspeed-close-test") } || $0.title.contains("lightspeed-close-test")
            }
        default:
            return "error: usage: close-test chrome <tabId> | page | finder-window | safari | terminal | iterm | ghostty"
        }
        guard let target else { return "error: no such item in the catalog" }
        do {
            try await closeItem(target)
            return "closed \(target.kind.rawValue) (\(target.id.source.rawValue))"
        } catch {
            return "error: \(error)"
        }
    }

    /// `dispatch test-tab <tabId> <instruction>`: the same dispatch ↵ makes in instruct mode
    /// (current dispatcher, auto-send and adoption included), for a tab `chrome open` opened.
    private func testTab(_ rest: [String]) async -> String {
        guard rest.count == 3, let tab = Int(rest[1]), !rest[2].trimmingCharacters(in: .whitespaces).isEmpty else {
            return "error: usage: dispatch test-tab <tabId> <instruction>"
        }
        guard let pid = opened[tab] else { return "error: tab \(tab) wasn't opened with `chrome open` in this run" }
        let id = ItemID(source: .chrome, key: "\(pid):\(tab)")
        var item: Item?
        for _ in 0..<30 {
            item = await findItem(id)
            if item != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let item else { return "error: tab \(tab) isn't in the catalog yet" }
        let instruction = rest[2]
        return await MainActor.run {
            let request = DispatchRequest(target: item, instruction: instruction, context: Dispatchers.context(for: item))
            let dispatcher = Dispatchers.current()
            Task { @MainActor in
                do {
                    _ = try await dispatcher.dispatch(request)
                    try? Dispatchers.store.record(request)
                } catch {
                    Log.error("dispatch failed: \(error.localizedDescription)")
                }
            }
            return "dispatching tab \(tab): prompt \(request.prompt.count) chars, autoSend=\(Dispatchers.autoSend)"
        }
    }

    func run(_ args: [String]) async -> String {
        // chrome versions | where <tabId> | open <url> [--with <anchorTabId>] | group | ungroup | close | reload-helpers
        if args == ["dispatch", "status"] { return await MainActor.run { AdoptionWatcher.shared.statusText() } }
        if args.first == "dispatch", args.dropFirst().first == "test-tab" { return await testTab(Array(args.dropFirst())) }
        if args.first == "close-test" { return await closeTest(Array(args.dropFirst())) }
        // count <source>: how many items a source publishes (a number only).
        if args.count == 2, args[0] == "count" {
            let items = await itemsOf(SourceID(rawValue: args[1]))
            let running = items.filter { $0.status == .running }.count
            return "items=\(items.count) running=\(running)"
        }
        // refresh: re-read the sources that read on show (AppleScript ones), as a show would.
        if args == ["refresh"] {
            await MainActor.run { refresh() }
            return "ok"
        }
        // open-check <source> <n>: opens the source's n-th item (0-based, in published order)
        // and reports whether a window of its app then shows its title (yes/no, no titles).
        if args.count == 3, args[0] == "open-check", let n = Int(args[2]) {
            let items = await itemsOf(SourceID(rawValue: args[1]))
            guard items.indices.contains(n) else { return "error: only \(items.count) items" }
            let item = items[n]
            do { try await performItem(.activate, item) } catch { return "error: \(error)" }
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(200))
                let windows = await itemsOf(.windows).filter { $0.bundleID == item.bundleID }
                if windows.contains(where: { $0.title == item.title || $0.title.contains(item.title) }) {
                    return "kind=\(item.kind.rawValue) shown=yes"
                }
            }
            let windows = await itemsOf(.windows).filter { $0.bundleID == item.bundleID }
            return "kind=\(item.kind.rawValue) windows=\(windows.count) shown=no"
        }
        // shown <source> <key>: whether a window of the item's app now has the item's title
        // (yes/no only), to check a deep link opened the right session.
        if args.count == 3, args[0] == "shown" {
            guard let item = await itemsOf(SourceID(rawValue: args[1])).first(where: { $0.id.key == args[2] }) else {
                return "error: no such item"
            }
            let windows = await itemsOf(.windows).filter { $0.bundleID == item.bundleID }
            let hit = windows.contains { $0.title == item.title || $0.title.contains(item.title) }
            return "windows=\(windows.count) shown=\(hit ? "yes" : "no")"
        }
        // browser status | close-all: Lightspeed's own pages (counts only).
        if args == ["browser", "status"] {
            return await MainActor.run {
                let b = Browser.shared
                return "engine=\(Browser.engine.rawValue) pages=\(b.pages.count) key=\(b.keyPage != nil) savedSession=\((UserDefaults.standard.data(forKey: Browser.sessionKey).flatMap { try? JSONDecoder().decode([SavedPage].self, from: $0) })?.count ?? 0)"
            }
        }
        if args.count == 3, args[0] == "browser", args[1] == "open", let url = URL(string: args[2]),
            ["http", "https"].contains(url.scheme ?? "")
        {
            let id = await MainActor.run { Browser.shared.open(url, activate: false).id }
            openedPages.append(id)
            return "opened=1 page=\(id.prefix(8))"
        }
        if args == ["browser", "close-all"] {
            return await MainActor.run {
                let n = Browser.shared.pages.count
                Browser.shared.closeAll()
                return "closed=\(n)"
            }
        }
        guard args.first == "chrome" else { return "error: unknown command (try: chrome versions, dispatch status, browser status)" }
        guard let chrome = Composition.chromeSource else { return "error: Chrome source not running" }
        let rest = Array(args.dropFirst())
        // Stable numbering (by profile id), since labels can repeat ("Chrome") and the
        // connected list is ordered by focus.
        let profiles = chrome.connectedProfiles.sorted { $0.id < $1.id }
        func number(_ i: Int) -> Int? { rest.indices.contains(i) ? Int(rest[i]) : nil }
        func label(_ pid: String) -> String {
            guard let i = profiles.firstIndex(where: { $0.id == pid }) else { return "profile ? (disconnected)" }
            return "profile \(i + 1) (\(profiles[i].label))"
        }

        switch rest.first {
        case "versions":
            if profiles.isEmpty { return "connected profiles=0" }
            return (["connected profiles=\(profiles.count)"]
                + profiles.map { "\(label($0.id)): version \($0.extensionVersion ?? "unknown")" }).joined(separator: "\n")

        case "where":
            guard rest.count == 2, let tab = number(1) else { return "error: usage: chrome where <tabId>" }
            guard let (pid, group) = await chrome.locate(tabId: tab) else { return "error: no connected profile has tab \(tab)" }
            return "\(label(pid)): group \(group.map(String.init) ?? "unknown (helper before 0.2.0)")"

        case "open":
            let usage = "error: usage: chrome open <http(s) url> [--with <anchorTabId>]"
            guard rest.count == 2 || (rest.count == 4 && rest[2] == "--with"), let url = URL(string: rest[1]),
                ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            else { return usage }
            var profile: String?
            if rest.count == 4 {
                guard let anchor = number(3) else { return usage }
                guard let (pid, _) = await chrome.locate(tabId: anchor) else { return "error: no connected profile has tab \(anchor)" }
                profile = pid
            }
            do {
                let r = try await chrome.openBackgroundTab(url, profile: profile)
                guard let reply = r.reply, reply.ok else { return "error: \(r.reply?.error ?? r.failure ?? "no reply")" }
                guard let tab = reply.tabId else {
                    return "opened in profile \(r.label), but its helper (version \(r.version ?? "unknown")) doesn't report tab ids. Reload the helper, then close that tab by hand."
                }
                opened[tab] = r.profileID
                return "tab \(tab) \(label(r.profileID)) window \(reply.windowId.map(String.init) ?? "unknown")"
            } catch {
                return "error: \(error.localizedDescription)"
            }

        case "group":
            guard rest.count == 3, let tab = number(1), let anchor = number(2) else { return "error: usage: chrome group <tabId> <anchorTabId>" }
            guard opened[tab] != nil else { return "error: tab \(tab) wasn't opened with `chrome open` in this run" }
            return Self.summarize(await chrome.broadcast(.groupTabWith(tabId: tab, anchorTabId: anchor))) { r in
                "ok group \(r.groupId.map(String.init) ?? "?") window \(r.windowId.map(String.init) ?? "?")"
            }

        case "ungroup":
            guard rest.count == 2, let tab = number(1) else { return "error: usage: chrome ungroup <tabId>" }
            guard opened[tab] != nil else { return "error: tab \(tab) wasn't opened with `chrome open` in this run" }
            return Self.summarize(await chrome.broadcast(.ungroupTab(tabId: tab))) { _ in "ok" }

        case "close":
            guard rest.count == 2, let tab = number(1) else { return "error: usage: chrome close <tabId>" }
            guard let pid = opened[tab] else { return "error: tab \(tab) wasn't opened with `chrome open` in this run" }
            do {
                let r = try await chrome.send(.closeTab(tabId: tab), toProfile: pid)
                guard r.ok else { return "error: \(r.error ?? "unknown")" }
                opened[tab] = nil
                return "closed tab \(tab) in \(label(pid))"
            } catch {
                return "error: \(error.localizedDescription)"
            }

        case "reload-helpers":
            return Self.summarize(await chrome.broadcast(.reloadSelf)) { r in "reloading (was version \(r.version ?? "?"))" }

        default:
            return "error: usage: chrome versions|where <tabId>|open <url> [--with <anchorTabId>]|group <tabId> <anchorTabId>|ungroup <tabId>|close <tabId>|reload-helpers"
        }
    }

    /// One line per profile. Errors come from the extension (Chrome's messages name ids only).
    static func summarize(_ replies: [ChromeSource.ProfileReply], ok: (ChromeReply) -> String) -> String {
        if replies.isEmpty { return "error: no connected profiles" }
        let order = replies.map(\.profileID).sorted()
        var lines: [String] = []
        var successes = 0
        for r in replies {
            let v = "\(r.label), v\(r.version ?? "?")"
            let n = (order.firstIndex(of: r.profileID) ?? 0) + 1
            if let reply = r.reply, reply.ok {
                successes += 1
                lines.append("profile \(n) (\(v)): \(ok(reply))")
            } else if let reply = r.reply, reply.isNotFound {
                lines.append("profile \(n) (\(v)): notFound")
            } else {
                lines.append("profile \(n) (\(v)): error: \(r.reply?.error ?? r.failure ?? "no reply")")
            }
        }
        let head = successes == 0 ? "error: no profile succeeded" : "ok in \(successes) of \(replies.count) profiles"
        return ([head] + lines).joined(separator: "\n")
    }
}
