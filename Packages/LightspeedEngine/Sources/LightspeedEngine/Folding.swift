import Foundation

/// Case- and diacritic-insensitive text, as an array of Unicode scalar values.
///
/// Every comparison in the engine runs on folded scalars, so "Café" and "cafe" are equal.
/// Folding works one Character at a time so each folded scalar can be traced back to the
/// Character it came from (for highlighting).
enum Fold {
    /// Folds `text`.
    static func scalars(_ text: String) -> [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity(text.utf8.count)
        for ch in text { append(ch, to: &out) }
        return out
    }

    /// Folds `text` and returns, for each folded scalar, the offset of the Character it came from.
    static func scalarsWithOrigins(_ text: String) -> (scalars: [UInt32], origins: [Int]) {
        var out: [UInt32] = []
        var origins: [Int] = []
        for (offset, ch) in text.enumerated() {
            let before = out.count
            append(ch, to: &out)
            for _ in before..<out.count { origins.append(offset) }
        }
        return (out, origins)
    }

    private static func append(_ ch: Character, to out: inout [UInt32]) {
        if let ascii = ch.asciiValue {
            // ASCII fast path ("\r\n" also lands here, as 0x0A).
            out.append(UInt32(ascii >= 65 && ascii <= 90 ? ascii + 32 : ascii))
        } else {
            for s in String(ch).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .unicodeScalars
            {
                out.append(s.value)
            }
        }
    }

    static func isWhitespace(_ v: UInt32) -> Bool {
        if v < 128 { return v == 32 || (v >= 9 && v <= 13) }
        return Unicode.Scalar(v)?.properties.isWhitespace ?? false
    }

    /// Letters and digits. Everything else separates words.
    static func isAlnum(_ v: UInt32) -> Bool {
        if v < 128 {
            return (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || (v >= 65 && v <= 90)
        }
        guard let s = Unicode.Scalar(v) else { return false }
        return s.properties.isAlphabetic || s.properties.numericType != nil
    }

    /// Word-start flags: position k starts a word when it is first or follows a non-alphanumeric.
    static func wordStarts(_ s: [UInt32]) -> [Bool] {
        var flags = [Bool](repeating: false, count: s.count)
        for k in s.indices { flags[k] = k == 0 || !isAlnum(s[k - 1]) }
        return flags
    }

    /// Splits on non-alphanumerics into words (used for keywords, subtitles and hosts).
    static func words(_ s: [UInt32]) -> [[UInt32]] {
        var result: [[UInt32]] = []
        var current: [UInt32] = []
        for v in s {
            if isAlnum(v) {
                current.append(v)
            } else if !current.isEmpty {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Splits on whitespace into query tokens.
    static func tokens(_ s: [UInt32]) -> [[UInt32]] {
        var result: [[UInt32]] = []
        var current: [UInt32] = []
        for v in s {
            if isWhitespace(v) {
                if !current.isEmpty { result.append(current); current = [] }
            } else {
                current.append(v)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// A 64-bit "which characters occur" mask, used to reject items before matching.
    /// If a token has a character whose bit is missing from an item's mask, no tier can match.
    static func bit(_ v: UInt32) -> UInt64 {
        let b: UInt32
        switch v {
        case 97...122: b = v - 97                       // a-z: 0-25
        case 48...57: b = 26 + (v - 48)                 // 0-9: 26-35
        case 0..<128: b = 36 + (v % 8)                  // other ASCII: 36-43
        default: b = 44 + (v % 20)                      // everything else: 44-63
        }
        return 1 << UInt64(b)
    }

    static func mask(_ s: [UInt32]) -> UInt64 {
        var m: UInt64 = 0
        for v in s { m |= bit(v) }
        return m
    }
}
