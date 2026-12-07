import Darwin
import Foundation

/// Appends one line per event to the host's log. Records event names and byte counts only,
/// never titles or URLs.
public final class HostLog: @unchecked Sendable {
    private let handle: FileHandle?
    private let lock = NSLock()
    private let pid = getpid()

    public static func defaultPath(home: String = NSHomeDirectory()) -> String {
        home + "/Library/Logs/Lightspeed/chrome-host.log"
    }

    /// Opens the log for appending, starting it afresh once it passes 1 MB.
    public init(path: String = HostLog.defaultPath()) {
        let fm = FileManager.default
        try? fm.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? Int, size > 1_000_000 {
            try? fm.removeItem(atPath: path)
        }
        if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }
        handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
    }

    public func log(_ event: String, _ fields: KeyValuePairs<String, Int> = [:]) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var line = "\(stamp) pid=\(pid) \(event)"
        for (k, v) in fields { line += " \(k)=\(v)" }
        line += "\n"
        lock.lock()
        defer { lock.unlock() }
        try? handle?.write(contentsOf: Data(line.utf8))
    }
}

/// The native messaging host's whole job: relay framed JSON between Chrome (stdin/stdout)
/// and the Lightspeed app (Unix socket), both ways.
///
/// - It connects to the socket and retries every `retryInterval` while the app isn't there.
/// - It remembers the latest message of each state type (hello, tabs, bookmarks, history) and
///   replays them, in that order, whenever it (re)connects, so a freshly started app gets the
///   whole picture at once. While the app is away, replies are dropped.
/// - It tells the extension whether the app is connected (`hostStatus`).
/// - `run()` returns when Chrome closes stdin.
public final class ChromeHostRelay: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var socketPath: String
        public var retryInterval: TimeInterval
        /// The browser that started the host (`LaunchingApp`), sent to the app first on every
        /// connection as `{"type":"hostInfo","browserBundleID":…}`. Nil sends nothing.
        public var browserBundleID: String?
        public init(
            socketPath: String = UnixSocket.defaultPath(), retryInterval: TimeInterval = 1, browserBundleID: String? = nil
        ) {
            self.socketPath = socketPath
            self.retryInterval = retryInterval
            self.browserBundleID = browserBundleID
        }
    }

    public static let stateTypes = ["hello", "tabs", "bookmarks", "history"]

    private let input: Int32
    private let output: Int32
    private let configuration: Configuration
    private let log: HostLog?

    private let lock = NSLock()  // guards socketFD, latest, stopped, and writes to the socket
    private let outputLock = NSLock()  // serialises writes to Chrome
    private var socketFD: Int32 = -1
    private var latest: [String: Data] = [:]
    private var stopped = false
    private let wake = DispatchSemaphore(value: 0)
    private let connectorDone = DispatchSemaphore(value: 0)

    public init(input: Int32, output: Int32, configuration: Configuration = .init(), log: HostLog? = nil) {
        self.input = input
        self.output = output
        self.configuration = configuration
        self.log = log
    }

    /// Blocks until Chrome closes stdin (or sends a frame we must reject), then tears down.
    public func run() {
        signal(SIGPIPE, SIG_IGN)
        log?.log("start")
        sendToChrome(status: false)
        let connector = Thread { [self] in
            connectLoop()
            connectorDone.signal()
        }
        connector.name = "lightspeed-chrome-host.socket"
        connector.start()

        var decoder = FrameDecoder()
        readLoop: while let chunk = UnixSocket.readChunk(input) {
            let messages: [Data]
            do {
                messages = try decoder.append(chunk)
            } catch {
                if case FrameError.oversized(let n) = error { log?.log("reject-oversized", ["bytes": n]) }
                break readLoop
            }
            for message in messages { fromChrome(message) }
        }
        log?.log("stdin-closed")

        lock.lock()
        stopped = true
        if socketFD >= 0 { shutdown(socketFD, SHUT_RDWR) }
        lock.unlock()
        wake.signal()
        connectorDone.wait()
        log?.log("exit")
    }

    // MARK: Chrome -> app

    private func fromChrome(_ message: Data) {
        let type = wireMessageType(message) ?? "?"
        let framed = Frame.encode(message)
        lock.lock()
        defer { lock.unlock() }
        if Self.stateTypes.contains(type) { latest[type] = message }
        guard socketFD >= 0 else {
            log?.log("from-chrome-buffered:\(type)", ["bytes": message.count])
            return
        }
        do {
            try UnixSocket.writeAll(socketFD, framed)
            log?.log("from-chrome:\(type)", ["bytes": message.count])
        } catch {
            // The reader thread sees the shutdown and reconnects; latest state is replayed then.
            shutdown(socketFD, SHUT_RDWR)
            log?.log("socket-write-failed:\(type)", ["bytes": message.count])
        }
    }

    private func hostInfoMessage() -> Data? {
        guard let id = configuration.browserBundleID else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["type": "hostInfo", "browserBundleID": id], options: [.sortedKeys])
    }

    // MARK: app -> Chrome

    private func connectLoop() {
        while true {
            lock.lock()
            let isStopped = stopped
            lock.unlock()
            if isStopped { return }

            guard let fd = try? UnixSocket.connect(path: configuration.socketPath) else {
                _ = wake.wait(timeout: .now() + configuration.retryInterval)
                continue
            }
            lock.lock()
            if stopped {
                lock.unlock()
                close(fd)
                return
            }
            socketFD = fd
            if let info = hostInfoMessage() { _ = try? UnixSocket.writeAll(fd, Frame.encode(info)) }
            var replayed = 0
            for type in Self.stateTypes {
                guard let message = latest[type] else { continue }
                if (try? UnixSocket.writeAll(fd, Frame.encode(message))) != nil { replayed += 1 }
            }
            lock.unlock()
            log?.log("socket-connected", ["replayed": replayed])
            sendToChrome(status: true)

            var decoder = FrameDecoder()
            readLoop: while let chunk = UnixSocket.readChunk(fd) {
                guard let messages = try? decoder.append(chunk) else { break readLoop }
                for message in messages { toChrome(message) }
            }

            lock.lock()
            socketFD = -1
            close(fd)
            let isStoppedNow = stopped
            lock.unlock()
            log?.log("socket-closed")
            if isStoppedNow { return }
            sendToChrome(status: false)
            _ = wake.wait(timeout: .now() + configuration.retryInterval)
        }
    }

    private func toChrome(_ message: Data) {
        guard message.count <= Frame.maxToChromeBytes else {
            log?.log("drop-oversized-to-chrome", ["bytes": message.count])
            return
        }
        writeToChrome(message)
        log?.log("to-chrome:\(wireMessageType(message) ?? "?")", ["bytes": message.count])
    }

    private func sendToChrome(status appConnected: Bool) {
        writeToChrome(Data("{\"type\":\"hostStatus\",\"appConnected\":\(appConnected),\"hostVersion\":1}".utf8))
    }

    private func writeToChrome(_ message: Data) {
        outputLock.lock()
        defer { outputLock.unlock() }
        try? UnixSocket.writeAll(output, Frame.encode(message))
    }
}
