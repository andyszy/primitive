import Foundation

/// A JSON value as far as this package cares about it. Objects and mixed arrays are skipped.
enum ScannedValue: Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case strings([String])
    case other
}

/// Reads the top-level keys of a JSON object from a byte prefix that may be cut off anywhere.
///
/// Only keys in `wanted` are decoded; every other value is skipped without allocating.
/// Scanning stops quietly at the first point the buffer runs out (or the JSON is malformed),
/// returning whatever was found before it. `complete` is true only when the closing brace
/// of the top-level object was reached, meaning no key can be missing because of truncation.
struct PrefixScanner {
    struct Result {
        var values: [String: ScannedValue] = [:]
        var complete = false
    }

    static func scan(_ bytes: UnsafeBufferPointer<UInt8>, wanted: Set<String>) -> Result {
        var scanner = PrefixScanner(bytes: bytes)
        return scanner.scanObject(wanted: wanted)
    }

    static func scan(_ data: [UInt8], wanted: Set<String>) -> Result {
        data.withUnsafeBufferPointer { scan($0, wanted: wanted) }
    }

    private let b: UnsafeBufferPointer<UInt8>
    private var i = 0

    private init(bytes: UnsafeBufferPointer<UInt8>) { self.b = bytes }

    // MARK: Byte constants

    private static let quote: UInt8 = 0x22  // "
    private static let backslash: UInt8 = 0x5C  // \
    private static let openBrace: UInt8 = 0x7B  // {
    private static let closeBrace: UInt8 = 0x7D  // }
    private static let openBracket: UInt8 = 0x5B  // [
    private static let closeBracket: UInt8 = 0x5D  // ]
    private static let colon: UInt8 = 0x3A
    private static let comma: UInt8 = 0x2C

    private var atEnd: Bool { i >= b.count }

    private mutating func skipWhitespace() {
        while i < b.count {
            switch b[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i += 1
            default: return
            }
        }
    }

    // MARK: Top level

    private mutating func scanObject(wanted: Set<String>) -> Result {
        var result = Result()
        skipWhitespace()
        // Tolerate a UTF-8 byte order mark.
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { i = 3 }
        guard !atEnd, b[i] == Self.openBrace else { return result }
        i += 1
        var remaining = wanted.count
        while true {
            skipWhitespace()
            guard !atEnd else { return result }
            if b[i] == Self.closeBrace {
                result.complete = true
                return result
            }
            if b[i] == Self.comma {
                i += 1
                continue
            }
            guard b[i] == Self.quote, let key = parseString() else { return result }
            skipWhitespace()
            guard !atEnd, b[i] == Self.colon else { return result }
            i += 1
            skipWhitespace()
            guard !atEnd else { return result }
            if wanted.contains(key), result.values[key] == nil {
                guard let value = parseValue() else { return result }
                result.values[key] = value
                remaining -= 1
                if remaining == 0 {
                    // Everything we asked for is here; the rest of the file cannot add to it.
                    return result
                }
            } else {
                guard skipValue() else { return result }
            }
        }
    }

    // MARK: Values

    private mutating func parseValue() -> ScannedValue? {
        guard !atEnd else { return nil }
        switch b[i] {
        case Self.quote:
            return parseString().map(ScannedValue.string)
        case Self.openBracket:
            return parseStringArray()
        case Self.openBrace:
            return skipValue() ? .other : nil
        default:
            return parseScalar()
        }
    }

    /// Parses `[ "a", "b" ]`. Arrays holding anything else come back as `.other`.
    private mutating func parseStringArray() -> ScannedValue? {
        let start = i
        i += 1
        var strings: [String] = []
        while true {
            skipWhitespace()
            guard !atEnd else { return nil }
            switch b[i] {
            case Self.closeBracket:
                i += 1
                return .strings(strings)
            case Self.comma:
                i += 1
            case Self.quote:
                guard let s = parseString() else { return nil }
                strings.append(s)
            default:
                i = start
                return skipValue() ? .other : nil
            }
        }
    }

    private mutating func parseScalar() -> ScannedValue? {
        let start = i
        while i < b.count {
            switch b[i] {
            case Self.comma, Self.closeBrace, Self.closeBracket, 0x20, 0x09, 0x0A, 0x0D:
                return scalar(from: start, to: i)
            default:
                i += 1
            }
        }
        // Ran out mid-token: a number cut short would be wrong, so report truncation.
        return nil
    }

    private func scalar(from start: Int, to end: Int) -> ScannedValue? {
        let token = UnsafeBufferPointer(rebasing: b[start..<end])
        if token.elementsEqual("true".utf8) { return .bool(true) }
        if token.elementsEqual("false".utf8) { return .bool(false) }
        if token.elementsEqual("null".utf8) { return .null }
        let text = String(decoding: token, as: UTF8.self)
        if let d = Double(text) { return .number(d) }
        return .other
    }

    /// Skips any value. Returns false if the buffer ends first.
    private mutating func skipValue() -> Bool {
        guard !atEnd else { return false }
        switch b[i] {
        case Self.quote:
            return skipString()
        case Self.openBrace, Self.openBracket:
            var depth = 0
            while i < b.count {
                let c = b[i]
                if c == Self.quote {
                    guard skipString() else { return false }
                    continue
                }
                if c == Self.openBrace || c == Self.openBracket {
                    depth += 1
                } else if c == Self.closeBrace || c == Self.closeBracket {
                    depth -= 1
                    if depth == 0 {
                        i += 1
                        return true
                    }
                }
                i += 1
            }
            return false
        default:
            return parseScalar() != nil
        }
    }

    private mutating func skipString() -> Bool {
        i += 1  // opening quote
        while i < b.count {
            let c = b[i]
            if c == Self.backslash {
                i += 2
            } else if c == Self.quote {
                i += 1
                return true
            } else {
                i += 1
            }
        }
        return false
    }

    /// Parses a string starting at the opening quote. Returns nil if it is cut off.
    private mutating func parseString() -> String? {
        i += 1  // opening quote
        let start = i
        // Fast path: no escapes.
        while i < b.count {
            let c = b[i]
            if c == Self.quote {
                let s = String(decoding: UnsafeBufferPointer(rebasing: b[start..<i]), as: UTF8.self)
                i += 1
                return s
            }
            if c == Self.backslash { break }
            i += 1
        }
        guard i < b.count else { return nil }
        // Slow path with escapes.
        var out = [UInt8](UnsafeBufferPointer(rebasing: b[start..<i]))
        while i < b.count {
            let c = b[i]
            if c == Self.quote {
                i += 1
                return String(decoding: out, as: UTF8.self)
            }
            if c != Self.backslash {
                out.append(c)
                i += 1
                continue
            }
            guard i + 1 < b.count else { return nil }
            let e = b[i + 1]
            i += 2
            switch e {
            case 0x22: out.append(0x22)
            case 0x5C: out.append(0x5C)
            case 0x2F: out.append(0x2F)
            case 0x62: out.append(0x08)  // b
            case 0x66: out.append(0x0C)  // f
            case 0x6E: out.append(0x0A)  // n
            case 0x72: out.append(0x0D)  // r
            case 0x74: out.append(0x09)  // t
            case 0x75:  // u
                guard let unit = readHex4() else { return nil }
                var scalarValue = UInt32(unit)
                if (0xD800...0xDBFF).contains(unit) {
                    // High surrogate: expect \uDC00-\uDFFF next.
                    guard i + 1 < b.count else { return nil }
                    if b[i] == Self.backslash, b[i + 1] == 0x75 {
                        i += 2
                        guard let low = readHex4() else { return nil }
                        if (0xDC00...0xDFFF).contains(low) {
                            scalarValue = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                        } else {
                            scalarValue = 0xFFFD
                        }
                    } else {
                        scalarValue = 0xFFFD
                    }
                } else if (0xDC00...0xDFFF).contains(unit) {
                    scalarValue = 0xFFFD
                }
                let scalar = Unicode.Scalar(scalarValue) ?? "\u{FFFD}"
                out.append(contentsOf: Array(String(Character(scalar)).utf8))
            default:
                out.append(e)
            }
        }
        return nil
    }

    private mutating func readHex4() -> UInt16? {
        guard i + 4 <= b.count else { return nil }
        var v: UInt16 = 0
        for _ in 0..<4 {
            let c = b[i]
            let d: UInt16
            switch c {
            case 0x30...0x39: d = UInt16(c - 0x30)
            case 0x41...0x46: d = UInt16(c - 0x41 + 10)
            case 0x61...0x66: d = UInt16(c - 0x61 + 10)
            default: return nil
            }
            v = v << 4 | d
            i += 1
        }
        return v
    }
}

extension ScannedValue {
    /// Converts a JSONSerialization value into the scanner's shape (used by the full-parse fallback).
    init(foundation value: Any) {
        switch value {
        case let s as String: self = .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                self = .number(n.doubleValue)
            }
        case is NSNull: self = .null
        case let a as [Any]:
            let strings = a.compactMap { $0 as? String }
            self = strings.count == a.count ? .strings(strings) : .other
        default: self = .other
        }
    }

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var number: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    var bool: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    var strings: [String]? {
        if case .strings(let v) = self { return v }
        return nil
    }
}
