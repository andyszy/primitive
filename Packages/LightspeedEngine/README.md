# LightspeedEngine

The ranking engine for Lightspeed. It has one entry point:

```swift
let results = search(Query(text: "light", scope: .all, mode: .global, now: .now), in: snapshot)
```

`search` is a pure function. It does no I/O and never reads a clock; `now` comes in with the query.
Build a `Snapshot(items:mru:)` when a source publishes new items, not on every keystroke: building
one folds every title and works out a recency order, which is what makes each keystroke cheap
(about 0.4 ms for 5,000 items in a release build).

## The rules

These are the behaviours the tests check. If the app does something different, one of these
sentences or the code is wrong.

1. Text is compared without regard to case or accents, so "cafe" finds "Café".
2. A row matches in one of six tiers, best first:
   the title starts with the query;
   a later word in the title starts with it;
   the query is the initials of words in the title ("lld" for "Lightspeed launcher design");
   a keyword, subtitle word, URL host word or status word starts with it, or the URL starts with it;
   the query appears somewhere inside the title;
   the query's letters appear in order in the title, scattered, and good enough to pass a quality bar.
3. With several words in the query, every word has to match somewhere, and the row gets the tier of
   its worst word. If the whole query, spaces included, starts the title, that is the top tier.
4. The scattered-letters tier only counts a match that stays above its quality bar after every
   letter, so in practice it starts at a word start. This means typing one more letter can never make
   a new scattered match appear.
5. Rows are ordered by tier, then by recency, then open before closed, then by title, then by id, so
   the same input always gives the same order. Recency means place in the MRU list first; items not in
   the list come after, newest `lastUsed` first.
6. With exactly one character typed, only the first two tiers count.
7. With three or more characters typed, scattered-letter rows are dropped whenever the same scope has
   a better row.
8. Because of rules 4 to 7, typing more of a word never lifts a row to a better tier, rows that keep
   their tier keep their order, and the top row stays on top for as long as it keeps its tier.
9. With nothing typed, the list shows recents: items in the MRU list in that order, then anything
   else that is open or was used in the last 24 hours. The first row is where you are now, so the second
   row is selected and Enter takes you back to the previous thing. A Claude session that is waiting
   for you is not pinned to the top; it sits where its recency puts it.
10. With nothing typed and a scope other than All chosen, the list shows everything in that scope,
    most recent first.
11. Text that looks like a URL gives an "Open …" row at the top. URL-like means no spaces and either a
    scheme (`https://`, `chrome://`), `localhost`, an IPv4 address, or a dotted host ending in a
    two-letter country code or a common ending such as `.com`, `.app`, `.dev` or `.school`, with an
    optional port and path. Without a scheme, `https://` is added, or `http://` for localhost and IP
    addresses.
12. Any non-empty query ends with two rows: "Ask Claude: …" (opening
    `claude://claude.ai/new?q=…`) and then "Search Google for …". The query is percent-encoded in
    both, so `&`, `#` and spaces arrive intact.
13. Summoned over Chrome's address bar with the text still equal to the tab's URL, the list is the
    usual recents with "Reload this tab" added first and selected, so Enter stays in Chrome. Once you
    edit the text it is an ordinary query, and pages open in the current tab.
14. Summoned over Chrome (address bar or new tab), tabs, history, bookmarks and web rows come before
    Claude sessions, windows and apps within the same tier.
15. History and bookmarks only appear once something is typed. In global mode they appear only in
    the Web scope.
16. Summoned for a new Chrome tab, if the typed URL is already open in a tab, a "Switch to open tab"
    row for the most recent such tab comes before "Open … in new tab". An exact URL match (ignoring
    `https://`, `www.` and trailing slashes) wins; a bare host such as `github.com` also matches any
    tab on that host. That tab is not repeated further down.
17. Typing "waiting" or "running" finds Claude sessions with that status.
18. Each scope chip's count is the number of item rows that scope would show for the current text,
    whichever scope is active. The URL, switch-to-tab, Ask Claude, Search Google and Reload rows are
    not counted.
19. At most `maxRows` item rows are returned (50 unless the query says otherwise); the extra rows in
    rules 11 to 13 and 16 come on top of that.

## What Enter does (`Verb`)

| Row | Global | Chrome address bar | Chrome new tab |
|---|---|---|---|
| Tab, window, running app | switch to it | switch to it | switch to it |
| App that isn't running | open | open | open |
| Claude session | resume | resume | resume |
| History, bookmark, typed URL | open (in Chrome) | go in current tab | open in new tab |
| Already-open tab for a typed URL | | | switch to open tab |
| Fallback rows | ask Claude / search Google | same | same |

## Tests

`swift test` covers each rule with small fixtures, plus a typing-stability property test,
determinism with shuffled input, and a 5,000-item benchmark that prints its timing
(`swift test -c release --filter Benchmark` for the real number).
