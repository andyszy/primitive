import ChromeWire
import Darwin
import Foundation

/// Listens on the Unix socket and speaks framed JSON with each host (one per Chrome profile).
/// Reads happen on one serial dispatch queue; events come out as an AsyncStream.
final class ChromeServer: @unchecked Sendable {
    enum Event: Sendable {
        case connected(Int)
        case message(Int, Data)
        case closed(Int)
    }

    let path: String
    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let queue = DispatchQueue(label: "lightspeed.chrome.server")
    private let lock = NSLock()
    private var listenSource: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    private var nextID = 1

    private final class Connection {
        let fd: Int32
        let source: DispatchSourceRead
        var decoder = FrameDecoder()
        init(fd: Int32, source: DispatchSourceRead) {
            self.fd = fd
            self.source = source
        }
    }

    init(path: String) {
        self.path = path
        (events, continuation) = AsyncStream<Event>.makeStream()
    }

    func start() throws {
        let fd = try UnixSocket.listen(path: path)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll(fd) }
        source.setCancelHandler { close(fd) }
        lock.withLock { listenSource = source }
        source.resume()
    }

    func stop() {
        let (listener, conns) = lock.withLock { () -> (DispatchSourceRead?, [Int: Connection]) in
            defer {
                listenSource = nil
                connections = [:]
            }
            return (listenSource, connections)
        }
        listener?.cancel()
        unlink(path)
        for (id, c) in conns {
            c.source.cancel()
            continuation.yield(.closed(id))
        }
    }

    var connectionCount: Int { lock.withLock { connections.count } }

    /// Sends one framed message. Returns false if the connection is gone or the write failed.
    @discardableResult
    func send(_ message: Data, to id: Int) -> Bool {
        guard let c = lock.withLock({ connections[id] }) else { return false }
        do {
            try UnixSocket.writeAll(c.fd, Frame.encode(message))
            return true
        } catch {
            queue.async { [weak self] in self?.drop(id) }
            return false
        }
    }

    private func acceptAll(_ listenFD: Int32) {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { return }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let id = lock.withLock { () -> Int in
                let id = nextID
                nextID += 1
                connections[id] = Connection(fd: fd, source: source)
                return id
            }
            source.setEventHandler { [weak self] in self?.readAvailable(id) }
            source.setCancelHandler { close(fd) }
            continuation.yield(.connected(id))
            source.resume()
        }
    }

    private func readAvailable(_ id: Int) {
        guard let c = lock.withLock({ connections[id] }) else { return }
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buf.withUnsafeMutableBytes { read(c.fd, $0.baseAddress, $0.count) }
            if n > 0 {
                do {
                    for m in try c.decoder.append(buf[0..<n]) { continuation.yield(.message(id, m)) }
                } catch {
                    drop(id)  // oversized frame: the stream can't be trusted any more
                    return
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                return
            } else {
                drop(id)
                return
            }
        }
    }

    private func drop(_ id: Int) {
        guard let c = lock.withLock({ connections.removeValue(forKey: id) }) else { return }
        c.source.cancel()
        continuation.yield(.closed(id))
    }
}
