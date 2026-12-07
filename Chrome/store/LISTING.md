# Chrome Web Store listing: Lightspeed Helper 0.4.0

Everything below is for pasting into the Web Store developer dashboard. Upload
`Chrome/store/dist/lightspeed-helper-0.4.0.zip` (build it with `Chrome/store/package.sh`).

## Store listing tab

**Name:** Lightspeed Helper

**Category:** Productivity (second choice: Tools)

**Language:** English

**Short description** (122 characters; the limit is 132):

> Lets the Lightspeed Mac launcher search and switch your Chrome tabs, history and bookmarks. Needs the free Lightspeed app.

**Detailed description:**

```
Lightspeed Helper connects Chrome to the Lightspeed launcher on your Mac, so you can find an open tab, a page from your history or a bookmark from the same search box you use for everything else, and jump straight to it.

It needs the free Lightspeed Mac app. On its own the extension does nothing, and it only talks to Lightspeed on the same Mac.

What it does
- Sends your open tabs (title, address and which window each is in) to Lightspeed, so you can switch to one by typing a few letters of its name.
- Sends your bookmarks and the last 90 days of history, up to 3,000 pages, so Lightspeed can find pages you have visited before.
- Carries out what you pick in Lightspeed: switch to a tab, open a page, close a tab, move a tab to its own window, or group a tab with another.
- Reads the Google account your Chrome profile is signed in to, so tabs from your work and personal profiles are labeled apart. You can type your own profile name in the extension's options instead.

Where your data goes
Nowhere except the Lightspeed app on the same Mac. The extension talks to it through Chrome's native messaging, which is a local channel on your computer. It has no server, no account, no analytics and no tracking. Lightspeed's privacy policy has the details.

Set up
1. Install Lightspeed on your Mac and open it once.
2. Add this extension. Do it in each Chrome profile you use.
3. Open the extension's options. It says "Connected to Lightspeed." when it works.

Remove the extension any time from chrome://extensions and Lightspeed goes back to working without it.
```

**Single purpose** (dashboard field "Single purpose description"):

> Connect Chrome to the Lightspeed launcher app on the same Mac, so Lightspeed can list this profile's tabs, history and bookmarks and switch to the one the user picks.

**Visibility:** Unlisted for the beta (Distribution tab, Visibility: Unlisted). Only people with the link can install it. Switch to Public later if wanted.

**Privacy policy URL:** https://lightspeed.example/privacy (placeholder; replace with the real address of `site/privacy.html` once the site is live)

**Graphics still to supply in the dashboard:** at least one 1280x800 (or 640x400) screenshot, and a 440x280 small promo tile. The 128x128 icon comes from the package (`icons/icon128.png`).

## Privacy practices tab

### Permission justifications

Paste each into the matching box.

**tabs**
> Lightspeed lists this profile's open tabs and switches to the one the user picks. The extension reads each tab's title, address, window, pinned and audible state and favicon address, and uses tabs.update, tabs.create, tabs.remove, tabs.move, tabs.group and tabs.ungroup to carry out the user's choice (switch to a tab, open a page, close a tab, move it to another window, group it). All of it goes only to the Lightspeed app on the same Mac.

**identity**
> Used only to call identity.getProfileUserInfo, which returns the Google account this Chrome profile is signed in to. Lightspeed shows that account next to tabs when several Chrome profiles are connected, so the user can tell a work tab from a personal one. Nothing is signed in to or authorized with this permission, and no token is requested.

**identity.email**
> Lets identity.getProfileUserInfo return the profile's email address. The address is used as the profile's display label in Lightspeed (for example "work@example.com") and is sent only to the Lightspeed app on the same Mac. The user can type their own label in the extension's options, which replaces it.

**nativeMessaging**
> This is how the extension talks to the Lightspeed Mac app. It opens one native messaging connection (chrome.runtime.connectNative to the host "dev.lightspeed.chrome") and sends tab, history and bookmark data over it. Lightspeed sends back commands such as "switch to this tab". The extension makes no network requests of its own.

**history**
> Lightspeed lets the user search pages they have visited. The extension reads the last 90 days of history, up to 3,000 entries (title, address, last visit time, visit count), with history.search, and refreshes the list when history changes. It goes only to the Lightspeed app on the same Mac and is used only to answer the user's searches in Lightspeed.

**bookmarks**
> Lightspeed lets the user search bookmarks. The extension reads the bookmark tree with bookmarks.getTree (title and address of each bookmark) and sends it, again when bookmarks change, only to the Lightspeed app on the same Mac. It never creates, edits or deletes bookmarks.

**storage**
> Stores a random ID that tells this Chrome profile apart from the user's other profiles, the optional profile name typed in the options page, and the current connection status shown on that page (chrome.storage.local), plus the time a window last had focus (chrome.storage.session). Nothing else is stored.

**alarms**
> Two timers. A 30-second one reconnects to Lightspeed if Chrome has stopped the extension's background service worker. A 10-minute one resends the history list so Lightspeed stays current. No user-facing scheduling.

**Host permissions:** none requested.

**Remote code:** No. All code is in the package; nothing is fetched and run.

### Data use disclosures

What the extension handles, so tick these boxes under "What user data do you plan to collect":

- **Personally identifiable information:** yes. The email address of the Google account the profile is signed in to (for labeling profiles).
- **Web history:** yes. Open tab addresses and titles, 90 days of browsing history, and bookmarks.
- Everything else (health, financial and payment information, authentication information, personal communications, location, user activity such as clicks and keystrokes, website content): no.

None of it leaves the device. It goes only to the Lightspeed app on the same Mac through native messaging. The dashboard's "collect" boxes are the closest fit for this, so describe it that way in any free-text field: "Data is read by the extension and passed only to the user's own Lightspeed app on the same computer. It is not sent to any server, sold or shared."

Tick all three certifications:

- I do not sell or transfer user data to third parties, outside of the approved use cases.
- I do not use or transfer user data for purposes unrelated to the item's single purpose.
- I do not use or transfer user data to determine creditworthiness or for lending purposes.

## Notes for reviewers (Test instructions field)

```
Lightspeed Helper does nothing on its own. It is the Chrome half of Lightspeed, a free launcher for macOS, and it needs that app running on the same Mac. Everything it sends goes to the app over Chrome native messaging (host name: dev.lightspeed.chrome). It makes no network requests.

To test:
1. Download and open the free Lightspeed app: https://github.com/andyszy/lightspeed
2. Open Lightspeed once. It installs the small native messaging host file that lets Chrome reach it.
3. Install this extension and open its options page. It should say "Connected to Lightspeed."
4. Open Lightspeed's search window (its menu bar icon shows "Chrome: connected"), type part of an open tab's title and press Return. Chrome switches to that tab.

Without the Mac app, the options page says "Not connected to Lightspeed", which is expected, and the extension sends nothing.

Permissions: tabs, history and bookmarks are read and sent only to the local app so you can search them in Lightspeed. identity and identity.email are used only to label which Chrome profile a tab came from. The extension has no host permissions, no content scripts and no remote code.
```

## Before submitting

- Extension ID: the Store assigns its own ID, and it will differ from the development ID (`oacjclaoelpmehgfcnoiagjalkjkciib`) because the Store does not use the `key` in the manifest for a new item. The Mac app's native messaging host file lists the allowed extension ID (see `Chrome/PROTOCOL.md`). After the first upload, copy the new ID from the dashboard and add `chrome-extension://<new id>/` to `allowed_origins` in the app, or Chrome will refuse to connect the Store version to Lightspeed.
- The reviewer note above gives a GitHub link for the app. Make sure a downloadable build is there before submitting.
- Replace the privacy policy URL placeholder with the live address of `site/privacy.html`.
