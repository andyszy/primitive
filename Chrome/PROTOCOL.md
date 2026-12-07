# Chrome bridge: protocol and setup details

```
Chrome profile ──(native messaging, stdio)──> lightspeed-chrome-host ──(Unix socket)──> Lightspeed app
  extension    <──────────────────────────── one host per profile  <────────────────── ChromeSource
```

## Extension id

`manifest.json` carries a fixed public `key`, so every unpacked install gets the same id:

    oacjclaoelpmehgfcnoiagjalkjkciib

Derivation: base64-decode `key` (a DER SubjectPublicKeyInfo of a 2048-bit RSA key), SHA-256 it,
take the first 32 hex digits and map `0-f` to `a-p`. Check it with:

```sh
python3 -c "import json,base64,hashlib;k=base64.b64decode(json.load(open('Chrome/extension/manifest.json'))['key']);print(''.join(chr(97+int(c,16)) for c in hashlib.sha256(k).hexdigest()[:32]))"
```

The private key was generated in a scratch folder and deleted (`rm -P`) right after. It is not
needed: unpacked loading only uses the public key, and the extension is never published.

## Host manifest

The app writes `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/dev.lightspeed.chrome.json`
with `NativeHostInstaller.install(hostPath:)`:

```json
{
  "allowed_origins" : [
    "chrome-extension://oacjclaoelpmehgfcnoiagjalkjkciib/"
  ],
  "description" : "Lightspeed launcher bridge",
  "name" : "dev.lightspeed.chrome",
  "path" : "/Applications/Lightspeed.app/Contents/MacOS/lightspeed-chrome-host",
  "type" : "stdio"
}
```

`path` is wherever the app bundle is (`NativeHostInstaller.hostPath(inAppBundle:)`); it must be
absolute. The app build has to copy the `lightspeed-chrome-host` product into
`Contents/MacOS`. Chrome Beta, Canary and Chromium read from their own folders
(`Google/Chrome Beta`, `Google/Chrome Canary`, `Chromium`).

## Framing

The same framing on both hops: a 4-byte little-endian length, then that many bytes of UTF-8
JSON. Limits: 64 MiB for any message toward the app (a larger header closes the connection
without reading the body), 1 MB for any message toward Chrome (Chrome's own limit; the host drops
larger ones).

The socket is `~/Library/Application Support/Lightspeed/chrome.sock`, mode 0600, in a 0700
folder. The app refuses to start listening if another process already answers on it and removes
a stale file otherwise. `LIGHTSPEED_CHROME_SOCKET` overrides the path for the host.

## Messages from the extension

Every message starts with `"type"` (the host reads it without parsing the rest) and carries
`profileInstanceId` (random, kept in `chrome.storage.local`) and `profileLabel` (set on the
options page, default "Chrome").

| type | when | body |
|---|---|---|
| `hello` | on connect, on label change | `extensionVersion`, `incognitoAllowed` |
| `tabs` | on connect, then 50 ms after any tab or window event | `focusedWindowId`, `lastFocusedWindowId` (normal windows only), `lastFocusedAt` (ms), `windows[]` {`windowId`, `focused`, `type`, `state`, `incognito`}, `tabs[]` {`tabId`, `windowId`, `index`, `title`, `url`, `favIconUrl`, `active`, `pinned`, `audible`, `incognito`, `lastAccessed`, `groupId` (-1 for none; 0.2.0+)} |
| `bookmarks` | on connect, 2 s after a bookmark change | `items[]` {`title`, `url`} |
| `history` | on connect, every 10 min, 5 s after a visit | `items[]` {`title`, `url`, `lastVisitTime`, `visitCount`, `typedCount`}: last 90 days, at most 3000 |
| `reply` | answer to a command | `id`, `ok`, `error?`, plus `tab` for `getActiveTab`, `windowId` for `moveTabToNewWindow`, `tabId` and `windowId` for `openTab` (0.2.0+), `groupId` and `windowId` for `groupTabWith`, `version` for `reloadSelf` |

Every `tabs` message is a full snapshot. Incognito windows and tabs are left out unless the
extension is allowed in incognito. The signed-in profile email is not sent: reading it needs
the `identity` permission.

## Messages to the extension

- `{"type":"hostStatus","appConnected":bool,"hostVersion":1}` from the host: at start and
  whenever the socket connects or drops. The options page shows it.
- `{"type":"command","id":"…","name":"…", …}` from the app, answered by a `reply` with the same id:

| name | arguments | what it does |
|---|---|---|
| `activateTab` | `tabId`, `windowId` | `tabs.update(active)` then `windows.update(focused)` |
| `navigateActiveTab` | `url` | loads `url` in the active tab of the last focused normal window |
| `openTab` | `url`, `active` | new tab in the last focused normal window (a new window if there is none); 0.2.0+ replies with its `tabId` |
| `closeTab` | `tabId` | `tabs.remove` |
| `moveTabToNewWindow` | `tabId`, `popup` | `windows.create({tabId, type: popup ? 'popup' : 'normal'})`. Chrome's docs list no restriction on `tabId` with type `popup`; not yet tried in a real Chrome |
| `moveTabToWindow` | `tabId`, `windowId` | `tabs.move` to the end, select it, focus the window |
| `getActiveTab` | | replies `tab` {`tabId`, `windowId`, `title`, `url`} |
| `resync` | | sends hello, tabs, bookmarks and history again |
| `focusAddressBar` | | always fails: no extension API can focus the address bar |
| `groupTabWith` | `tabId`, `anchorTabId` | 0.2.0+. If this profile has no tab `anchorTabId`, fails with error `notFound`. Fails if the anchor isn't in a group (`groupId` -1) or `tabId` isn't in this profile. Otherwise moves `tabId` to the end of the anchor's window if it's elsewhere (it stays inactive), then `tabs.group({tabIds:[tabId], groupId})`. Replies `groupId`, `windowId` |
| `ungroupTab` | `tabId` | 0.2.0+. `tabs.ungroup`; `notFound` if the tab isn't in this profile |
| `reloadSelf` | | 0.2.0+. Replies `version`, then `chrome.runtime.reload()` 200 ms later; the new code reconnects and sends `hello` with its version |

Grouping commands go to every connected profile, since tab ids are unique across Chrome's
profiles but each extension sees only its own: exactly one profile should succeed and the rest
reply `notFound`. Helpers older than 0.2.0 answer the new commands with `unknown command …`.
`tabs.group`, `tabs.ungroup` and `tab.groupId` need no `tabGroups` permission, so none was added.

## Debug CLI

`Lightspeed.app/Contents/MacOS/lightspeed-ctl` talks to the running app over
`~/Library/Application Support/Lightspeed/control.sock` (mode 0600, same user only; not opened
by `--self-test` or `--show-once` runs). One JSON array of arguments per connection, plain text
back. It prints ids, counts and status, never titles or URLs.

    lightspeed-ctl chrome versions
    lightspeed-ctl chrome where <tabId>                 # which profile has it, and its groupId
    lightspeed-ctl chrome open https://example.com      # background tab: prints tab id, profile, window
    lightspeed-ctl chrome open https://example.com --with <anchorTabId>   # in the anchor's profile
    lightspeed-ctl chrome group <tabId> <anchorTabId>
    lightspeed-ctl chrome ungroup <tabId>
    lightspeed-ctl chrome close <tabId>
    lightspeed-ctl chrome reload-helpers
    lightspeed-ctl dispatch status                       # pending tab-adoption watchers, last 5 outcomes
    lightspeed-ctl dispatch test-tab <tabId> "<instruction>"   # a real dispatch, as ↵ does, for a tab `chrome open` opened

Profiles are numbered 1..N by profile id (stable across focus changes), with the label in
parentheses, since labels often repeat. `open` without `--with` uses the most recently focused
profile; tabs can't cross profiles, so open a tab to group with `--with` the anchor.

## Tab adoption after a dispatch

When ↵ dispatches an instruction for an extension tab, the app notes the tab groups in that
tab's profile, then watches that profile's snapshots for up to 3 minutes. The first new group
is taken to be the one Claude in Chrome made for the session (`tabs_context_mcp` with
`createIfEmpty: true`), and the app sends `groupTabWith` once, anchored on a tab of that group.
The watch also ends if the tab closes or the profile disconnects. A newer dispatch for the same
tab replaces the older watch. With two watches waiting in one profile, the oldest gets the first
new group: a guess, since Chrome doesn't say which session made a group. This path may group the
dispatch's own target tab; the `lightspeed-ctl` restriction below still applies to the CLI.

`group`, `ungroup` and `close` only accept tabs that `chrome open` opened during the current
run of the app, so they can't move or close one of the user's own tabs.

## The host

`lightspeed-chrome-host` is started by Chrome, one per profile, and exits when Chrome closes
its stdin. It keeps trying the socket every second. It remembers the latest `hello`, `tabs`,
`bookmarks` and `history` and replays them each time it connects, so an app that starts after
Chrome still gets everything at once; replies are dropped while the app is away. It logs event
names and byte counts (never titles or URLs) to `~/Library/Logs/Lightspeed/chrome-host.log`,
starting the file afresh past 1 MB.

## Keeping the service worker alive

The open native port keeps an MV3 service worker running (Chrome 105+). A 30-second alarm, the
shortest Chrome allows, reconnects if Chrome stopped the worker anyway. Reconnects back off from
1 s to 60 s and reset once the host answers. `minimum_chrome_version` is 121 for
`tab.lastAccessed`.

Chrome has no `windows` permission (the windows API needs none), so it isn't listed.
