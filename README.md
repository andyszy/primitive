# Primitive

Primitive is a launcher for macOS 27 that lives in the menu bar. Press ⌘Space, type a few letters, and jump straight to the Chrome tab, window, app or AI session you were thinking of.

## What it lists

- Chrome tabs, across all your profiles, each marked with its profile
- Windows that are open right now
- Apps, running or installed
- Claude sessions (Code and Cowork), including ones running in a terminal
- ChatGPT and Codex threads
- GitHub Copilot sessions

Anything you type that looks like a web address gets an "Open" row. Every search also ends with "Ask Claude" and "Search Google".

## Keys

| Key | What it does |
|---|---|
| ⌘Space | Open Primitive (⌥Space if ⌘Space is taken) |
| Type | Filter the list |
| ↵ | Go to the highlighted item |
| ⌘1 to ⌘7 | Switch scope: All, Tabs, Claude, Windows, Apps, Web, This App |
| ⌘⌫ | Close the highlighted tab, window or app |
| ⇥ | Attach an instruction to a tab or window; ↵ then hands it to Claude |
| Esc | Dismiss |

Primitive also takes over ⌘L, ⌘T and ⇧⌘A in any app, so those open the panel in place of whatever they did before. Each app has its own switch in the menu bar menu if you want one back.

## Requirements

- macOS 27
- Device Control and Data Access (System Settings › Privacy & Security, called Accessibility before macOS 27), which Primitive asks for the first time you open it. It needs this to see windows and to raise the one you pick.
- For Chrome tabs: the Primitive Helper extension, which is optional. Without it Primitive falls back to AppleScript for tabs, and you lose history, bookmarks and profile names. Setup steps are in [Chrome/README.md](Chrome/README.md).

## Privacy

Everything stays on your Mac. Primitive has no server and no analytics, and it sends nothing about you anywhere.

It reads other apps' local data (Claude's session files, the ChatGPT and Copilot session databases) read-only, and keeps only titles, times and folders in memory.

The network requests it makes itself are site favicons for your Chrome tabs, plus the pages you open in its built-in browser.

## Build from source

You need Xcode with the macOS 27 SDK.

```sh
cd App && ./build.sh
```

That builds a release binary, signs it with your Apple Development identity if you have one (ad hoc otherwise, and macOS will then forget the permissions on every build), and installs `Primitive.app` into `~/Applications`. Add `--run` to launch it afterwards.

## Tests

Each package has its own tests. Run `swift test` inside each of these folders:

```sh
cd App && swift test
cd Packages/LightspeedCore && swift test
cd Packages/LightspeedEngine && swift test
cd Packages/ClaudeSource && swift test
cd Packages/SystemSources && swift test
cd Packages/ChromeSource && swift test
cd Packages/AgentAppSources && swift test
```

## How it fits together

`LightspeedCore` holds the shared types: `Item`, the `Source` protocol, and the actions you can take on an item. `LightspeedEngine` is a pure function from a snapshot of items plus a query to ranked results, with no I/O and no clock, so its behaviour is pinned down by rules in its [README](Packages/LightspeedEngine/README.md) and by tests. Each place Primitive looks is a `Source` in its own package that publishes a fresh list of items whenever something changes: `SystemSources` (windows and apps), `ClaudeSource` (Claude sessions), `AgentAppSources` (ChatGPT and Copilot, read from their SQLite files) and `ChromeSource`. Chrome tabs arrive from the helper extension through a native messaging host (`primitive-chrome-host`) and a Unix socket, and `ChromeWire` is the dependency-free piece that host shares with the app. The `App` target is the shell: a menu bar agent, the global hotkeys, the panel and its SwiftUI views, the built-in browser, and `LightspeedAppLogic`, a small library for the testable pieces such as turning a chosen row into an action and building a dispatch to Claude. `primitive-ctl` is a debugging command line for the running app, and `sketches/` holds the early design mockups and a WebKit spike.

## License

[MIT](LICENSE). Copyright 2026 Andy Szybalski.
