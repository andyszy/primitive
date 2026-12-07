# Lightspeed Helper for Chrome

A small Chrome extension that lets Lightspeed see your open tabs, history and bookmarks, and
switch to a tab when you pick it. It talks only to the Lightspeed app on this Mac.

## Before you start

Lightspeed has to be installed and opened once. Each time it starts, it checks for a small file
in Chrome's settings folder that tells Chrome how to reach Lightspeed, and writes it if it's
missing or out of date. Nothing to turn on. The Lightspeed menu bar icon has **Chrome: not
connected — Install Helper Extension…**, which opens these steps with a button that copies
`chrome://extensions` and one that shows the extension folder in Finder.

## Add it to Chrome

Do this once in each Chrome profile you use (Work, Personal and so on). Each profile keeps its
own list of extensions.

1. In Chrome, open a new tab, type `chrome://extensions` in the address bar and press Return.
2. Turn on **Developer mode** (the switch at the top right).
3. Click **Load unpacked**.
4. In the window that opens, go to the `lightspeed/Chrome/extension` folder and click **Select**.
5. A card called **Lightspeed Helper** appears. Its ID should read
   `oacjclaoelpmehgfcnoiagjalkjkciib`.
6. Optional: click **Details**, then **Extension options**, and give the profile a short name
   such as "Work". Lightspeed shows that name next to tabs when more than one profile is
   connected.

To repeat this for another profile, switch to it from the profile picture at the top right of
Chrome, then start again at step 1.

## How to tell it works

- In Lightspeed, your Chrome tabs show up as soon as you open it, and picking one switches to it.
- The extension's options page (step 6) says **Connected to Lightspeed.**
- If it says Lightspeed isn't running, open Lightspeed; it connects by itself within a few
  seconds.
- If it says it isn't connected at all, the file from "Before you start" is missing (for example
  after **Remove Chrome Helper Registration** in the menu): quit and reopen Lightspeed.
- The Lightspeed menu bar icon shows **Chrome: connected (N profiles)** once it works.

Chrome may show a "Developer mode extensions" notice when it starts. That's normal for an
extension loaded this way.

## Remove it

Go to `chrome://extensions`, find **Lightspeed Helper** and click **Remove**. Do it in each
profile where you added it. Lightspeed then falls back to reading tabs through macOS Automation
while it's open, which is slower and needs your permission once.

## For developers

- Wire protocol, the host manifest and the extension id: [PROTOCOL.md](PROTOCOL.md).
- Extension tests without Chrome: `node Chrome/test/harness.js`.
- Swift side: `Packages/ChromeSource` (`swift test`; `chrome-source-dump` prints counts).
