# Primitive: notes for agents

A macOS 27 menu bar launcher. [README.md](README.md) covers what it does and how the packages fit
together; ranking rules are in [Packages/LightspeedEngine/README.md](Packages/LightspeedEngine/README.md).
Code and package names still say "Lightspeed", the old name. The product is Primitive, bundle ID
`com.useprimitive.app`. Changing the bundle ID would break updates and everyone's permission grants.

Use US spelling.

## Privacy while debugging

The app reads real tabs, history, notes and AI conversations. Print counts and ids, never titles,
URLs or contents. Mask email addresses, and don't print the code-signing identity name.

## Dev builds

- `App/build.sh --run`. Plain `build.sh` installs to `~/Applications` but leaves the old copy
  running, so a fix looks broken. Before saying a change is live, compare the process start time
  (`ps -o lstart= -p $(pgrep -x Primitive)`) with the binary's modification time.
- The dev and released apps share settings, so a Mac that has run a dev build may skip first-run
  setup in the released one. The released app lives in `/Applications`.
- Two sessions building at once overwrite each other's copy in `~/Applications`.
- `swift test` runs per folder; the list is in the README. Extension tests: `node Chrome/test/harness.js`.

## Releasing

Ask Andy before shipping.

1. Bump `App/VERSION`, commit and push.
2. `cd App && ./release.sh` builds, signs, notarizes and writes the DMG and `appcast.xml` to `App/dist`.
3. `cd site && ./deploy.sh --prod` publishes the site, DMG and update feed.
4. Verify, with the new version number:
   - `curl -sI https://useprimitive.com/download` redirects to the new DMG.
   - `https://useprimitive.com/appcast.xml` shows the new `shortVersionString`, and every `url=` in it returns 200.
   - The downloaded DMG matches `App/dist` byte for byte (`cmp`).
   - `spctl -a -t open --context context:primary-signature -vv <dmg>` says `Notarized Developer ID`.

Keep old DMGs in `App/dist`: the deploy publishes whatever is there, and Sparkle builds deltas from them.

One-time setup on a Mac is described at the top of `App/release.sh`. The Sparkle signing key is in
the login keychain; without it, installed copies can't accept updates.

## Chrome helper

- Published on the Chrome Web Store as `phailjnlfbomocbdadcihdkegapcnheg`. The unpacked dev copy
  has a different ID (see [Chrome/PROTOCOL.md](Chrome/PROTOCOL.md)). The app trusts both.
- Build a store upload with `Chrome/store/package.sh`; listing text is in `Chrome/store/LISTING.md`.
- Chrome blocks extensions and automation on the developer dashboard, so Andy does uploads by hand.
  Don't work around it. Ask before anything is submitted for review.

## Website

- useprimitive.com is the Vercel project `primitive`. `useprimitive.app` and `www` redirect to it.
- Domains are registered at Hover; DNS is managed in Vercel.
- Keep the `google-site-verification` TXT record. Search Console and the store listing's Official URL
  depend on it.
