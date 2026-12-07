// lightspeed-ctl: runs a debug command in the running Lightspeed app over its control socket.
//
//   lightspeed-ctl chrome versions
//   lightspeed-ctl chrome open https://example.com [--with <anchorTabId>]
//   lightspeed-ctl chrome where <tabId>
//   lightspeed-ctl chrome group <tabId> <anchorTabId>
//   lightspeed-ctl chrome ungroup <tabId>
//   lightspeed-ctl chrome close <tabId>
//   lightspeed-ctl chrome reload-helpers
//   lightspeed-ctl dispatch status
//   lightspeed-ctl browser status | open <https-url> | close-all
//
// Prints ids, counts and status only. Exits 1 if the app reports an error.
import ChromeWire
import Darwin
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args == ["-h"] || args == ["--help"] {
    print("usage: lightspeed-ctl chrome versions|where <tabId>|open <url> [--with <anchorTabId>]|group <tabId> <anchorTabId>|ungroup <tabId>|close <tabId>|reload-helpers, or: dispatch status, or: browser status|open <url>|close-all")
    exit(args.isEmpty ? 2 : 0)
}
let path = ProcessInfo.processInfo.environment["LIGHTSPEED_CONTROL_SOCKET"]
    ?? NSHomeDirectory() + "/Library/Application Support/Lightspeed/control.sock"
let fd: Int32
do {
    fd = try UnixSocket.connect(path: path)
} catch {
    FileHandle.standardError.write(Data("lightspeed-ctl: can't reach the app (\(error)). Is Lightspeed running?\n".utf8))
    exit(1)
}
var request = try JSONSerialization.data(withJSONObject: args)
request.append(0x0A)
do { try UnixSocket.writeAll(fd, request) } catch {
    FileHandle.standardError.write(Data("lightspeed-ctl: write failed (\(error))\n".utf8))
    exit(1)
}
shutdown(fd, SHUT_WR)
var response = Data()
while let chunk = UnixSocket.readChunk(fd) { response.append(chunk) }
close(fd)
let text = String(decoding: response, as: UTF8.self)
print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
exit(text.hasPrefix("error") ? 1 : 0)
