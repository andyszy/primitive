// DORMANT SKETCH: how Lightspeed could fill logins in its own WKWebView.
// Nothing here runs `op`. The only provider compiled by default is FakeCredentialProvider.
// OPCredentialProvider is behind `#if LIGHTSPEED_OP_FILL` and is never built or called.
import Foundation
import WebKit

/// A login to fill. Secrets live only in memory, never in logs, argv or the clipboard.
struct Credential: Sendable {
    let username: String
    let password: String
}

protocol CredentialProvider: Sendable {
    /// Logins whose website matches `url` (host match, done by the provider).
    func credentials(for url: URL) async throws -> [Credential]
}

/// Fake provider used by the spike so the fill path can be exercised with no password manager.
struct FakeCredentialProvider: CredentialProvider {
    func credentials(for url: URL) async throws -> [Credential] {
        [Credential(username: "spike-user@example.com", password: "not-a-real-password")]
    }
}

#if LIGHTSPEED_OP_FILL
/// Sketch of an `op`-backed provider. Not compiled unless LIGHTSPEED_OP_FILL is defined.
/// Flow: `op item list --categories Login --format json` (includes each item's `urls`),
/// match hosts locally, then `op item get <id> --fields label=username,label=password
/// --reveal --format json`. Secrets come back on stdout only; nothing secret goes in argv.
/// The first call shows 1Password's approval prompt naming the requesting process.
struct OPCredentialProvider: CredentialProvider {
    var opPath = "/opt/homebrew/bin/op"

    func credentials(for url: URL) async throws -> [Credential] {
        guard let host = url.host() else { return [] }
        let list = try await run(["item", "list", "--categories", "Login", "--format", "json"])
        struct Summary: Decodable { let id: String; let urls: [U]?; struct U: Decodable { let href: String } }
        let ids = try JSONDecoder().decode([Summary].self, from: list)
            .filter { ($0.urls ?? []).contains { URL(string: $0.href)?.host()?.hasSuffix(host) == true } }
            .map(\.id)
        var out: [Credential] = []
        for id in ids.prefix(5) {
            let data = try await run(["item", "get", id, "--fields", "label=username,label=password",
                                      "--reveal", "--format", "json"])
            struct Field: Decodable { let label: String?; let value: String? }
            let fields = try JSONDecoder().decode([Field].self, from: data)
            let user = fields.first { $0.label == "username" }?.value ?? ""
            let pass = fields.first { $0.label == "password" }?.value ?? ""
            out.append(Credential(username: user, password: pass))
        }
        return out
    }

    private func run(_ args: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: opPath)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice  // never log op output
            p.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.terminationStatus == 0 ? cont.resume(returning: data)
                    : cont.resume(throwing: CocoaError(.featureUnsupported))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}
#endif

/// Page-side helpers, run in an isolated content world so page scripts can't see or hook them.
@MainActor
enum LoginForm {
    static let world = WKContentWorld.world(name: "lightspeed-fill")

    /// True when the page has a visible password field. Drives a "Fill login" row in the omnibox.
    static func hasPasswordField(in webView: WKWebView) async -> Bool {
        let js = """
        return [...document.querySelectorAll('input[type=password]')]
          .some(e => e.offsetParent !== null && !e.disabled);
        """
        let result = try? await webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: world)
        return (result as? Bool) ?? false
    }

    /// Fills the first visible password field and the text/email field before it.
    /// The secret is passed as an argument (never spliced into source) and dispatches
    /// input/change events so frameworks like React notice the new values.
    @discardableResult
    static func fill(_ c: Credential, in webView: WKWebView) async -> Bool {
        let js = """
        const set = (el, v) => {
          const proto = Object.getPrototypeOf(el);
          Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, v);
          el.dispatchEvent(new Event('input', {bubbles: true}));
          el.dispatchEvent(new Event('change', {bubbles: true}));
        };
        const inputs = [...document.querySelectorAll('input')].filter(e => e.offsetParent !== null);
        const pw = inputs.find(e => e.type === 'password');
        if (!pw) return false;
        const before = inputs.slice(0, inputs.indexOf(pw)).reverse();
        const user = before.find(e => ['text', 'email', 'tel'].includes(e.type) || e.autocomplete === 'username');
        if (user) set(user, username);
        set(pw, password);
        return true;
        """
        let result = try? await webView.callAsyncJavaScript(
            js, arguments: ["username": c.username, "password": c.password], in: nil, contentWorld: world)
        return (result as? Bool) ?? false
    }
}
