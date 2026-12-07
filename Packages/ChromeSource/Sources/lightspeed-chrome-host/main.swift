// The native messaging host Chrome starts for the Lightspeed Helper extension, one per profile.
// It relays Chrome's length-prefixed JSON between stdin/stdout and the Lightspeed app's socket,
// and exits when Chrome closes stdin. Chrome passes the caller's origin as the first argument;
// it is not needed.
//
//   lightspeed-chrome-host [chrome-extension://<id>/] [--parent-window=<n>]
//   LIGHTSPEED_CHROME_SOCKET=<path>   override the socket (for testing)

import ChromeWire
import Foundation

let environment = ProcessInfo.processInfo.environment
let socketPath = environment["LIGHTSPEED_CHROME_SOCKET"] ?? UnixSocket.defaultPath()
let relay = ChromeHostRelay(
    input: FileHandle.standardInput.fileDescriptor,
    output: FileHandle.standardOutput.fileDescriptor,
    configuration: .init(socketPath: socketPath),
    log: HostLog()
)
relay.run()
exit(0)
