import Foundation

/// Which icon a web page gets. Most sites have one icon, keyed by host. Google's editors share
/// docs.google.com, so each one (Docs, Sheets, Slides, Forms) gets its own key and a known icon,
/// which also covers history rows that never had a tab to report a favicon.
public enum SiteIcon {
    private static let googleEditors: [String: String] = [
        "document": "https://ssl.gstatic.com/docs/documents/images/kix-favicon-2023q4.ico",
        "spreadsheets": "https://ssl.gstatic.com/docs/spreadsheets/spreadsheets_2023q4.ico",
        "presentation": "https://ssl.gstatic.com/docs/presentations/images/favicon-2023q4.ico",
        "forms": "https://ssl.gstatic.com/docs/forms/device_home/android_192.png",
    ]

    /// The editor a docs.google.com URL belongs to ("presentation" for Slides), else nil.
    private static func googleEditor(_ url: URL) -> String? {
        guard url.host()?.lowercased() == "docs.google.com" else { return nil }
        let first = url.pathComponents.dropFirst().first ?? ""
        return googleEditors[first] == nil ? nil : first
    }

    /// The cache key: the host, plus the editor on docs.google.com.
    public static func key(for url: URL?) -> String? {
        guard let url, let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return googleEditor(url).map { host + "/" + $0 } ?? host
    }

    /// An icon URL known without asking the page, for sites that share a host.
    public static func knownIconURL(for url: URL?) -> URL? {
        guard let url, let editor = googleEditor(url) else { return nil }
        return googleEditors[editor].flatMap(URL.init(string:))
    }
}
