import AppKit
import SwiftUI

// The tour that follows the setup window on first launch: a few pages on the keys, ending
// with "Try It", which opens the panel.

struct TutorialPage: Identifiable {
    let id = UUID()
    let keys: [String]
    let title: String
    let body: String
    var detail: String? = nil
}

enum Tutorial {
    /// `hotkey`: the key that opens the panel right now (⌥Space while Spotlight has ⌘Space).
    static func pages(hotkey: String, hasClaude: Bool) -> [TutorialPage] {
        var pages: [TutorialPage] = []
        pages.append(TutorialPage(
            keys: hotkey == "⌘Space" ? ["⌘", "Space"] : ["⌥", "Space"],
            title: "Open Primitive from anywhere",
            body: hotkey == "⌘Space"
                ? "Press ⌘Space in any app. You can also click the aleph in the menu bar."
                : "Press ⌥Space in any app. Spotlight still has ⌘Space, and once you turn off its shortcut in System Settings › Keyboard › Keyboard Shortcuts, Primitive moves to ⌘Space."))
        pages.append(TutorialPage(
            keys: ["g", "m", "↵"],
            title: "Type where you want to go",
            body: "Your windows, apps, Chrome tabs, history and bookmarks\(hasClaude ? " and Claude sessions" : "") share one list. Type a few letters and press Return. An address like gmail.com takes you to the tab you already have open.",
            detail: "↑ ↓ move   ·   ⌘1 to ⌘7 jump to a chip like Tabs or Windows   ·   esc closes"))
        pages.append(TutorialPage(
            keys: ["⌘T", "⌘L", "⇧⌘A"],
            title: "Shortcuts inside your apps",
            body: "In Chrome, ⌘T opens a new tab through Primitive, ⌘L searches from the address bar, and ⇧⌘A finds any open tab."
                + (hasClaude ? " In Claude, ⌘T starts a new session and ⇧⌘A switches between sessions." : "")
                + " In other apps they open Primitive too.",
            detail: "To give an app its own shortcuts back, open Settings from the menu bar."))
        if hasClaude {
            pages.append(TutorialPage(
                keys: ["⇥"],
                title: "Hand a task to Claude",
                body: "Select a tab, window or app and press Tab to write an instruction about it. Press Return and Primitive opens a new Claude session with it."))
        }
        return pages
    }
}

struct TutorialView: View {
    let pages: [TutorialPage]
    let close: () -> Void
    let tryIt: () -> Void
    @State private var index = 0

    var body: some View {
        let page = pages[index]
        let last = index == pages.count - 1
        VStack(spacing: 0) {
            ZStack {
                LinearGradient(
                    colors: [Color.primitiveOrange.opacity(0.16), Color.primitiveOrange.opacity(0.05)],
                    startPoint: .top, endPoint: .bottom)
                HStack(spacing: 10) {
                    ForEach(Array(page.keys.enumerated()), id: \.offset) { _, key in KeyCap(text: key) }
                }
            }
            .frame(height: 150)
            VStack(alignment: .leading, spacing: 10) {
                Text(page.title).font(.title2.weight(.semibold))
                Text(page.body)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = page.detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24).padding(.top, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                HStack(spacing: 6) {
                    ForEach(pages.indices, id: \.self) { i in
                        Circle().fill(i == index ? Color.primitiveOrange : Color.secondary.opacity(0.3))
                            .frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if index == 0 {
                    Button("Skip", action: close).keyboardShortcut(.cancelAction)
                } else {
                    Button("Back") { index -= 1 }
                }
                Button(last ? "Try It" : "Next") { if last { tryIt() } else { index += 1 } }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.primitiveOrange)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.bottom, 20)
        }
        .frame(width: 520, height: 350)
    }
}

private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: text.count > 2 ? 26 : 34, weight: .medium, design: .rounded))
            .foregroundStyle(.primary)
            .padding(.horizontal, text.count > 1 ? 18 : 0)
            .frame(minWidth: 64, minHeight: 64)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.18), radius: 0, y: 3)
                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
    }
}

@MainActor
final class TutorialWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    var isOpen: Bool { window != nil }

    func show(hotkey: String, hasClaude: Bool, tryIt: @escaping () -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 350),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Welcome to Primitive"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: TutorialView(
            pages: Tutorial.pages(hotkey: hotkey, hasClaude: hasClaude),
            close: { [weak w] in w?.close() },
            tryIt: { [weak w] in
                w?.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: tryIt)
            }))
        w.delegate = self
        w.center()
        window = w
        NSApp.setActivationPolicy(.regular)
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        Log.notice("tutorial: shown")
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
