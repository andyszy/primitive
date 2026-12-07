import ChromeSource
import ChromeWire
import Darwin
import Foundation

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

    func run(_ args: [String]) async -> String {
        guard args.first == "chrome" else { return "error: unknown command (try: chrome versions)" }
        guard let chrome = Composition.chromeSource else { return "error: Chrome source not running" }
        let rest = Array(args.dropFirst())
        let profiles = chrome.connectedProfiles
        func number(_ i: Int) -> Int? { rest.indices.contains(i) ? Int(rest[i]) : nil }
        func label(_ pid: String) -> String { profiles.first { $0.id == pid }?.label ?? "unknown" }

        switch rest.first {
        case "versions":
            if profiles.isEmpty { return "connected profiles=0" }
            return (["connected profiles=\(profiles.count)"]
                + profiles.map { "profile \($0.label): version \($0.extensionVersion ?? "unknown")" }).joined(separator: "\n")

        case "open":
            guard rest.count == 2, let url = URL(string: rest[1]), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                return "error: usage: chrome open <http(s) url>"
            }
            do {
                let r = try await chrome.openBackgroundTab(url)
                guard let reply = r.reply, reply.ok else { return "error: \(r.reply?.error ?? r.failure ?? "no reply")" }
                guard let tab = reply.tabId else {
                    return "opened in profile \(r.label), but its helper (version \(r.version ?? "unknown")) doesn't report tab ids. Reload the helper, then close that tab by hand."
                }
                opened[tab] = r.profileID
                return "tab \(tab) profile \(r.label) window \(reply.windowId.map(String.init) ?? "unknown")"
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
                return "closed tab \(tab) in profile \(label(pid))"
            } catch {
                return "error: \(error.localizedDescription)"
            }

        case "reload-helpers":
            return Self.summarize(await chrome.broadcast(.reloadSelf)) { r in "reloading (was version \(r.version ?? "?"))" }

        default:
            return "error: usage: chrome versions|open <url>|group <tabId> <anchorTabId>|ungroup <tabId>|close <tabId>|reload-helpers"
        }
    }

    /// One line per profile. Errors come from the extension (Chrome's messages name ids only).
    static func summarize(_ replies: [ChromeSource.ProfileReply], ok: (ChromeReply) -> String) -> String {
        if replies.isEmpty { return "error: no connected profiles" }
        var lines: [String] = []
        var successes = 0
        for r in replies {
            let v = "v\(r.version ?? "?")"
            if let reply = r.reply, reply.ok {
                successes += 1
                lines.append("profile \(r.label) (\(v)): \(ok(reply))")
            } else if let reply = r.reply, reply.isNotFound {
                lines.append("profile \(r.label) (\(v)): notFound")
            } else {
                lines.append("profile \(r.label) (\(v)): error: \(r.reply?.error ?? r.failure ?? "no reply")")
            }
        }
        let head = successes == 0 ? "error: no profile succeeded" : "ok in \(successes) of \(replies.count) profiles"
        return ([head] + lines).joined(separator: "\n")
    }
}
