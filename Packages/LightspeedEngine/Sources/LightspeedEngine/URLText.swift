import Foundation

/// URL detection and normalization for typed text.
enum URLText {
    /// Returns the URL the text would open, or nil if the text does not look like a URL.
    ///
    /// URL-like means no whitespace and one of:
    /// - a scheme: `https://…`, `file:///…`, `chrome://settings`
    /// - `localhost`, optionally with `:port` and a path
    /// - an IPv4 address, optionally with `:port` and a path
    /// - a dotted host whose last label is a plausible TLD, optionally with `:port` and a path
    /// Text without a scheme gets `https://`, except localhost and IP addresses, which get `http://`.
    static func detect(_ text: String) -> URL? {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }

        if let range = text.range(of: "://") {
            let scheme = text[..<range.lowerBound]
            guard let first = scheme.first, first.isASCII, first.isLetter,
                scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }),
                range.upperBound < text.endIndex
            else { return nil }
            return URL(string: text)
        }

        let hostEnd = text.firstIndex(where: { "/?#".contains($0) }) ?? text.endIndex
        var host = text[..<hostEnd]
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard (1...5).contains(port.count), port.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            host = host[..<colon]
        }
        let h = host.lowercased()
        let scheme: String
        if h == "localhost" || isIPv4(h) {
            scheme = "http://"
        } else if isDomain(h) {
            scheme = "https://"
        } else {
            return nil
        }
        return URL(string: scheme + text)
    }

    /// The comparable form of a URL string: lowercased, without scheme, "www." or trailing slashes.
    static func key(_ s: String) -> String {
        var t = Substring(s.lowercased())
        if let r = t.range(of: "://") { t = t[r.upperBound...] }
        if t.hasPrefix("www.") { t = t.dropFirst(4) }
        while t.hasSuffix("/") { t = t.dropLast() }
        return String(t)
    }

    /// The host part of a key ("github.com/acme" → "github.com").
    static func host(ofKey key: String) -> Substring {
        key[..<(key.firstIndex(where: { "/?#:".contains($0) }) ?? key.endIndex)]
    }

    private static func isIPv4(_ h: String) -> Bool {
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4
            && parts.allSatisfy { p in
                (1...3).contains(p.count) && p.allSatisfy { $0.isASCII && $0.isNumber } && Int(p)! <= 255
            }
    }

    private static func isDomain(_ h: String) -> Bool {
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last else { return false }
        for label in labels {
            guard (1...63).contains(label.count), label.first != "-", label.last != "-",
                label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { return false }
        }
        return isPlausibleTLD(tld)
    }

    /// Any two-letter country code, or a common generic TLD. Keeps "Item.swift" from being a URL.
    private static func isPlausibleTLD(_ tld: Substring) -> Bool {
        guard tld.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return tld.count == 2 || genericTLDs.contains(String(tld))
    }

    private static let genericTLDs: Set<String> = [
        "com", "org", "net", "edu", "gov", "mil", "int", "app", "dev", "io", "info", "biz", "xyz",
        "site", "online", "tech", "store", "blog", "page", "cloud", "design", "school", "news",
        "shop", "art", "wiki", "live", "media", "network", "space", "website", "world", "zone",
        "local", "test", "localhost", "internal", "ai", "codes", "tools", "systems", "studio",
        "agency", "company", "email", "fyi", "lol", "run", "sh", "inc", "llc", "pro", "law",
    ]
}
