# LightspeedEngine

The ranking engine for Primitive. It has one entry point:

```swift
let results = search(Query(text: "light", scope: .all, mode: .global, now: .now), in: snapshot)
```

`search` is a pure function. It does no I/O and never reads a clock; `now` comes in with the query.
Build a `Snapshot(items:mru:)` when a source publishes new items, not on every keystroke: building
one folds every title and works out a recency order, which is what makes each keystroke cheap
(about 0.4 ms for 5,000 items in a release build). What the user picked before for the same text
comes in with the query too, as `Query.learned` (rules 20 and 21).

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
5. Apart from rules 21 and 22, rows are ordered by tier, then by recency, then open before closed, then by title, then by id, so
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
    addresses. Open tabs on that address come before it, so Enter goes to the tab you already have:
    the most recent tab on that exact URL, or for a bare host every open tab on that host (gmail.com
    counts as mail.google.com), then other open tabs whose title or address matches the text, five
    tabs at most. The Web scope has no tabs, so there the "Open …" row stays first.
12. Any non-empty query ends with two rows: "Ask Claude: …" (opening
    `claude://claude.ai/new?q=…`) and then "Search Google for …". Summoned over Chrome (⌘L, ⌘T) the
    two swap, so Google comes first. The query is percent-encoded in both, so `&`, `#` and spaces
    arrive intact.
13. Summoned over Chrome's address bar with the text still equal to the tab's URL, the list is the
    usual recents with "Reload this tab" added first and selected, so Enter stays in Chrome. Once you
    edit the text it is an ordinary query, and pages open in the current tab.
14. Summoned over Chrome (address bar or new tab), tabs, history, bookmarks and web rows come before
    Claude sessions, windows and apps within the same tier.
15. History and bookmarks only appear once something is typed. In global mode they appear only in
    the Web scope, except for the few rule 23 lets into All.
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
20. The app remembers picks. Opening a row with text typed credits that row with 1 for the text and
    0.5 for each shorter start of it ("cal" also credits "c" and "ca"). Text is folded as in rule 1,
    with runs of spaces collapsed. A page (tab, history entry, bookmark) is remembered by host and
    path, without scheme, "www.", query or fragment, so a tab and the history entry for the same page
    share their picks; it also credits its site (the host) at half weight. Credits halve every two
    weeks and are forgotten below 0.02. At most 2,000 texts and 20 rows per text are kept.
    (`PickMemory`; the app passes `memory.scores(for: text, now:)` in as `Query.learned`.)
21. A row picked before for exactly the typed text comes before every row that wasn't, highest
    credit first. It still has to match the text, but rules 6 and 7 don't drop it. Typing past what
    was picked ("calc" after picking for "cal") falls back to the usual order. A site's credit goes
    to the page that speaks for it (rule 22).
22. Busy sites rank high before any picks. A site's score is 2·log2(1 + typed) + 0.5·log2(1 + visits),
    with Chrome's typed and visit counts summed over the site's tabs and history. For each site one
    matching page speaks for it: the most picked, then an open tab, then the shortest URL (usually the
    root page), then the most recent; the site's other pages keep their usual place. When that page's
    title starts with the query (or a word of it does), or its host does:
    a score of 10 or more puts it above every row that wasn't picked (20 typed visits are enough);
    a score of 5 or more puts it just under the title-prefix rows, above everything else;
    under 5 changes nothing, so a site used now and then never beats an app whose name starts with
    the text. Picked rows (rule 21) always come first.
23. In global mode, the All scope with text typed also shows up to 3 history or bookmark rows, one per
    site: the page that speaks for a site (rule 22) gets in when the site was picked for the text or
    scores 5 or more and starts with the query. Most picked first, then highest score. If the site
    has a matching open tab, the tab speaks for it and no history row is added.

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
