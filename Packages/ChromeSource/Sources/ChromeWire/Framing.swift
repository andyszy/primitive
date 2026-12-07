import Foundation

/// Chrome's native messaging framing, used unchanged on the Lightspeed socket too:
/// a 4-byte length in little-endian (Chrome says "native byte order"; every Mac is
/// little-endian), then that many bytes of UTF-8 JSON.
public enum Frame {
    /// Chrome accepts up to 64 MiB from the extension to the host. We hold every hop to it.
    public static let maxMessageBytes = 64 * 1024 * 1024
    /// Chrome drops the connection if the host sends a single message over 1 MB.
    public static let maxToChromeBytes = 1024 * 1024

    public static func encode(_ payload: Data) -> Data {
        precondition(payload.count <= Int(UInt32.max))
        var out = Data(capacity: 4 + payload.count)
        let n = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: n) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}

public enum FrameError: Error, Equatable, Sendable {
    /// A frame header announced more than the limit. The stream cannot be resynchronised.
    case oversized(Int)
}

/// Accumulates bytes from any number of partial reads and returns whole messages.
public struct FrameDecoder: Sendable {
    public let maxMessageBytes: Int
    private var buffer: [UInt8] = []
    private var offset = 0

    public init(maxMessageBytes: Int = Frame.maxMessageBytes) {
        self.maxMessageBytes = maxMessageBytes
    }

    /// Bytes held that don't yet make a whole message.
    public var pendingByteCount: Int { buffer.count - offset }

    /// Appends bytes and returns every message they complete, in order.
    /// Throws as soon as a header announces an oversized message, before reading its body.
    public mutating func append<D: DataProtocol>(_ bytes: D) throws -> [Data] {
        buffer.append(contentsOf: bytes)
        var messages: [Data] = []
        while buffer.count - offset >= 4 {
            let length =
                Int(buffer[offset]) | Int(buffer[offset + 1]) << 8 | Int(buffer[offset + 2]) << 16
                | Int(buffer[offset + 3]) << 24
            if length > maxMessageBytes { throw FrameError.oversized(length) }
            guard buffer.count - offset - 4 >= length else { break }
            messages.append(Data(buffer[(offset + 4)..<(offset + 4 + length)]))
            offset += 4 + length
        }
        if offset > 0 && (offset == buffer.count || offset > 1 << 20) {
            buffer.removeFirst(offset)
            offset = 0
        }
        return messages
    }
}

/// The `type` of a wire message without parsing the whole JSON. The extension always puts
/// `type` first; anything else falls back to a full parse.
public func wireMessageType(_ message: Data) -> String? {
    let head = Array("{\"type\":\"".utf8)
    let bytes = Array(message.prefix(64))
    if bytes.starts(with: head), let end = bytes[head.count...].firstIndex(of: UInt8(ascii: "\"")) {
        return String(decoding: bytes[head.count..<end], as: UTF8.self)
    }
    guard let obj = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { return nil }
    return obj["type"] as? String
}
