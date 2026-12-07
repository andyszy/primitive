// Runs background.js against stubbed chrome.* APIs and checks the messages it sends and the
// commands it handles. No Chrome needed:   node Chrome/test/harness.js
'use strict';

const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert/strict');

function makeEvent() {
  const listeners = [];
  return {
    addListener: (fn) => listeners.push(fn),
    fire: (...args) => listeners.forEach((fn) => fn(...args)),
    count: () => listeners.length,
  };
}

function makeChrome() {
  const state = {
    windows: [
      { id: 1, focused: true, type: 'normal', state: 'normal', incognito: false },
      { id: 2, focused: false, type: 'normal', state: 'maximized', incognito: false },
      { id: 3, focused: false, type: 'normal', state: 'normal', incognito: true },
    ],
    tabs: [
      { id: 11, windowId: 1, groupId: 5, index: 0, title: 'Docs', url: 'https://docs.test/', favIconUrl: 'https://docs.test/f.ico', active: true, pinned: true, audible: false, incognito: false, lastAccessed: 1000 },
      { id: 12, windowId: 1, index: 1, title: 'Mail', url: 'https://mail.test/', active: false, pinned: false, audible: true, incognito: false, lastAccessed: 900 },
      { id: 21, windowId: 2, index: 0, title: '', url: '', pendingUrl: 'https://loading.test/', active: true, pinned: false, audible: false, incognito: false },
      { id: 31, windowId: 3, index: 0, title: 'Private', url: 'https://private.test/', active: true, pinned: false, audible: false, incognito: true },
    ],
    local: {},
    session: {},
    incognitoAllowed: false,
    calls: [],
    hostPresent: true,
  };
  const ports = [];
  // Clone into this realm: objects made inside the vm context fail deepStrictEqual.
  const rec = (a) => state.calls.push(JSON.parse(JSON.stringify(a)));
  const ev = () => makeEvent();
  const chrome = {
    _state: state,
    _ports: ports,
    runtime: {
      lastError: null,
      connectNative(name) {
        rec(['connectNative', name]);
        const port = {
          name,
          sent: [],
          onMessage: ev(),
          onDisconnect: ev(),
          postMessage(m) { port.sent.push(JSON.parse(JSON.stringify(m))); },
        };
        ports.push(port);
        if (!state.hostPresent) {
          setTimeout(() => {
            chrome.runtime.lastError = { message: 'Specified native messaging host not found.' };
            port.onDisconnect.fire();
            chrome.runtime.lastError = null;
          }, 0);
        }
        return port;
      },
      getManifest: () => ({ version: '0.2.0' }),
      reloaded: 0,
      reload() { this.reloaded++; },
      onStartup: ev(),
      onInstalled: ev(),
      optionsOpened: 0,
      openOptionsPage() { this.optionsOpened++; },
    },
    action: { onClicked: ev() },
    extension: { isAllowedIncognitoAccess: async () => state.incognitoAllowed },
    storage: {
      local: {
        get: async (keys) => {
          const ks = typeof keys === 'string' ? [keys] : keys;
          const out = {};
          for (const k of ks) if (k in state.local) out[k] = state.local[k];
          return out;
        },
        set: async (obj) => {
          const changes = {};
          for (const [k, v] of Object.entries(obj)) {
            changes[k] = { oldValue: state.local[k], newValue: v };
            state.local[k] = v;
          }
          chrome.storage.onChanged.fire(changes, 'local');
        },
      },
      session: {
        get: async (k) => (k in state.session ? { [k]: state.session[k] } : {}),
        set: async (obj) => { Object.assign(state.session, obj); },
      },
      onChanged: ev(),
    },
    alarms: {
      created: {},
      create(name, info) { this.created[name] = JSON.parse(JSON.stringify(info)); },
      onAlarm: ev(),
    },
    tabs: {
      TAB_ID_NONE: -1,
      onCreated: ev(), onRemoved: ev(), onUpdated: ev(), onActivated: ev(), onMoved: ev(),
      onAttached: ev(), onDetached: ev(), onReplaced: ev(),
      async update(tabId, props) {
        rec(['tabs.update', tabId, props]);
        const t = state.tabs.find((x) => x.id === tabId);
        if (!t) throw new Error(`No tab with id: ${tabId}.`);
        if (props.active) state.tabs.forEach((x) => { if (x.windowId === t.windowId) x.active = x === t; });
        if (props.url) t.url = props.url;
        return { ...t };
      },
      async query(q) {
        return state.tabs.filter((t) => (q.active === undefined || t.active === q.active) && (q.windowId === undefined || t.windowId === q.windowId)).map((t) => ({ ...t }));
      },
      async create(props) { rec(['tabs.create', props]); return { id: 99, ...props }; },
      async get(id) {
        const t = state.tabs.find((x) => x.id === id);
        if (!t) throw new Error(`No tab with id: ${id}.`);
        return { groupId: -1, ...t };
      },
      async group(opts) { rec(['tabs.group', opts]); return opts.groupId; },
      async ungroup(id) { rec(['tabs.ungroup', id]); },
      async remove(id) {
        rec(['tabs.remove', id]);
        if (!state.tabs.some((t) => t.id === id)) throw new Error(`No tab with id: ${id}.`);
        state.tabs = state.tabs.filter((t) => t.id !== id);
      },
      async move(id, props) { rec(['tabs.move', id, props]); return {}; },
    },
    windows: {
      WINDOW_ID_NONE: -1,
      onCreated: ev(), onRemoved: ev(), onFocusChanged: ev(), onBoundsChanged: ev(),
      async getAll(opts) {
        assert.ok(opts.populate);
        return state.windows
          .filter((w) => opts.windowTypes.includes(w.type))
          .map((w) => ({ ...w, tabs: state.tabs.filter((t) => t.windowId === w.id).map((t) => ({ ...t })) }));
      },
      async getLastFocused(opts) {
        const w = state.windows.find((x) => x.focused && opts.windowTypes.includes(x.type)) || state.windows[0];
        return { ...w };
      },
      async update(id, props) { rec(['windows.update', id, props]); return {}; },
      async create(props) { rec(['windows.create', props]); return { id: 77 }; },
    },
    history: {
      onVisited: ev(), onVisitRemoved: ev(),
      async search(q) {
        rec(['history.search', q]);
        return [
          { url: 'https://h1.test/', title: 'H1', lastVisitTime: 5, visitCount: 3, typedCount: 1 },
          { url: 'https://h2.test/', title: '', lastVisitTime: 4, visitCount: 1 },
        ];
      },
    },
    bookmarks: {
      onCreated: ev(), onRemoved: ev(), onChanged: ev(), onMoved: ev(),
      async getTree() {
        return [{ title: '', children: [
          { title: 'Bar', children: [{ title: 'BM1', url: 'https://bm1.test/' }, { title: 'Folder', children: [{ title: 'BM2', url: 'https://bm2.test/' }] }] },
          { title: 'Other', children: [] },
        ] }];
      },
    },
  };
  return chrome;
}

const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms));

function load(chrome) {
  const code = fs.readFileSync(path.join(__dirname, '..', 'extension', 'background.js'), 'utf8');
  const ctx = vm.createContext({ chrome, setTimeout, clearTimeout, console, crypto: require('crypto').webcrypto, Date, Math, JSON, Promise, Error, String, Object, Array });
  vm.runInContext(code, ctx, { filename: 'background.js' });
  return ctx;
}

async function command(port, msg) {
  const before = port.sent.length;
  port.onMessage.fire({ type: 'command', ...msg });
  for (let i = 0; i < 50 && port.sent.length === before; i++) await tick(1);
  return port.sent.slice(before).find((m) => m.type === 'reply' && m.id === msg.id);
}

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`ok - ${name}`);
}

(async () => {
  const chrome = makeChrome();
  load(chrome);
  await tick(20);
  const port = chrome._ports[0];

  await test('connects to the host and sends the full state on connect', async () => {
    assert.equal(chrome._ports.length, 1);
    assert.equal(port.name, 'com.useprimitive.chrome');
    assert.deepEqual(port.sent.map((m) => m.type), ['hello', 'tabs', 'bookmarks', 'history']);
    const pid = chrome._state.local.profileInstanceId;
    assert.ok(typeof pid === 'string' && pid.length > 8);
    for (const m of port.sent) {
      assert.equal(m.profileInstanceId, pid);
      assert.equal(m.profileLabel, 'Chrome');
      assert.equal(Object.keys(m)[0], 'type', 'type comes first so the host can read it cheaply');
    }
    assert.equal(port.sent[0].extensionVersion, '0.2.0');
    assert.equal(port.sent[0].incognitoAllowed, false);
  });

  await test('tab snapshot shape, incognito skipped, pendingUrl used', async () => {
    const tabs = port.sent.find((m) => m.type === 'tabs');
    assert.deepEqual(tabs.windows.map((w) => w.windowId), [1, 2]);
    assert.equal(tabs.focusedWindowId, 1);
    assert.equal(tabs.lastFocusedWindowId, 1);
    assert.ok(typeof tabs.lastFocusedAt === 'number');
    assert.deepEqual(tabs.tabs.map((t) => t.tabId), [11, 12, 21]);
    assert.deepEqual(Object.keys(tabs.tabs[0]).sort(), ['active', 'audible', 'favIconUrl', 'groupId', 'incognito', 'index', 'lastAccessed', 'pinned', 'tabId', 'title', 'url', 'windowId']);
    assert.deepEqual(tabs.tabs.map((t) => t.groupId), [5, -1, -1]);
    assert.equal(tabs.tabs[0].pinned, true);
    assert.equal(tabs.tabs[1].audible, true);
    assert.equal(tabs.tabs[2].url, 'https://loading.test/');
    assert.equal(tabs.tabs[2].lastAccessed, null);
    assert.deepEqual(tabs.windows[1], { windowId: 2, focused: false, type: 'normal', state: 'maximized', incognito: false });
  });

  await test('bookmarks are flattened and history uses 90 days / 3000', async () => {
    const bm = port.sent.find((m) => m.type === 'bookmarks');
    assert.deepEqual(bm.items, [{ title: 'BM1', url: 'https://bm1.test/' }, { title: 'BM2', url: 'https://bm2.test/' }]);
    const h = port.sent.find((m) => m.type === 'history');
    assert.equal(h.items.length, 2);
    assert.deepEqual(h.items[1], { title: '', url: 'https://h2.test/', lastVisitTime: 4, visitCount: 1, typedCount: 0 });
    const q = chrome._state.calls.find((c) => c[0] === 'history.search')[1];
    assert.equal(q.maxResults, 3000);
    assert.equal(q.text, '');
    assert.ok(Math.abs(Date.now() - q.startTime - 90 * 86400000) < 5000);
  });

  await test('alarms: 30 s keepalive and 10 min history refresh', async () => {
    assert.deepEqual(chrome.alarms.created['primitive-keepalive'], { periodInMinutes: 0.5 });
    assert.deepEqual(chrome.alarms.created['primitive-history'], { periodInMinutes: 10 });
  });

  await test('clicking the toolbar icon opens the options page', async () => {
    chrome.action.onClicked.fire({});
    assert.equal(chrome.runtime.optionsOpened, 1);
  });

  await test('tab events are debounced into one snapshot', async () => {
    const before = port.sent.length;
    chrome.tabs.onCreated.fire({});
    chrome.tabs.onUpdated.fire(11, { title: 'x' });
    chrome.tabs.onUpdated.fire(11, { mutedInfo: {} }); // ignored key
    chrome.tabs.onActivated.fire({});
    chrome.windows.onFocusChanged.fire(2);
    await tick(10);
    assert.equal(port.sent.length, before, 'nothing before the debounce');
    await tick(80);
    const after = port.sent.slice(before);
    assert.deepEqual(after.map((m) => m.type), ['tabs']);
  });

  await test('history visits are debounced (5 s) not sent immediately', async () => {
    const before = port.sent.length;
    chrome.history.onVisited.fire({});
    await tick(60);
    assert.equal(port.sent.slice(before).filter((m) => m.type === 'history').length, 0);
  });

  await test('hostStatus is recorded for the options page', async () => {
    port.onMessage.fire({ type: 'hostStatus', appConnected: true });
    await tick(5);
    assert.equal(chrome._state.local.status.appConnected, true);
    assert.equal(chrome._state.local.status.hostConnected, true);
  });

  await test('activateTab selects the tab and focuses its window', async () => {
    chrome._state.calls.length = 0;
    const r = await command(port, { id: 'a1', name: 'activateTab', tabId: 12, windowId: 1 });
    assert.deepEqual(r, { type: 'reply', id: 'a1', ok: true });
    assert.deepEqual(chrome._state.calls, [['tabs.update', 12, { active: true }], ['windows.update', 1, { focused: true }]]);
  });

  await test('getActiveTab answers from the last focused normal window', async () => {
    const r = await command(port, { id: 'g1', name: 'getActiveTab' });
    assert.equal(r.ok, true);
    assert.equal(r.tab.tabId, 12);
    assert.equal(r.tab.url, 'https://mail.test/');
  });

  await test('navigateActiveTab loads the URL in that tab', async () => {
    chrome._state.calls.length = 0;
    const r = await command(port, { id: 'n1', name: 'navigateActiveTab', url: 'https://go.test/' });
    assert.equal(r.ok, true);
    assert.deepEqual(chrome._state.calls[0], ['tabs.update', 12, { url: 'https://go.test/' }]);
  });

  await test('openTab opens in the last focused window', async () => {
    chrome._state.calls.length = 0;
    const r = await command(port, { id: 'o1', name: 'openTab', url: 'https://new.test/', active: false });
    assert.deepEqual(r, { type: 'reply', id: 'o1', ok: true, tabId: 99, windowId: 1 });
    assert.deepEqual(chrome._state.calls, [['tabs.create', { url: 'https://new.test/', active: false, windowId: 1 }]]);
  });

  await test('moveTabToNewWindow uses windows.create with tabId and popup type', async () => {
    chrome._state.calls.length = 0;
    const r = await command(port, { id: 'm1', name: 'moveTabToNewWindow', tabId: 11, popup: true });
    assert.deepEqual(r, { type: 'reply', id: 'm1', ok: true, windowId: 77 });
    assert.deepEqual(chrome._state.calls, [['windows.create', { tabId: 11, type: 'popup', focused: true }]]);
  });

  await test('moveTabToWindow moves, selects and focuses', async () => {
    chrome._state.calls.length = 0;
    const r = await command(port, { id: 'm2', name: 'moveTabToWindow', tabId: 11, windowId: 2 });
    assert.equal(r.ok, true);
    assert.deepEqual(chrome._state.calls.map((c) => c[0]), ['tabs.move', 'tabs.update', 'windows.update']);
  });

  await test('groupTabWith moves the tab to the anchor window and joins its group', async () => {
    chrome._state.calls.length = 0;
    const r = await command(port, { id: 'gt1', name: 'groupTabWith', tabId: 21, anchorTabId: 11 });
    assert.deepEqual(r, { type: 'reply', id: 'gt1', ok: true, groupId: 5, windowId: 1 });
    assert.deepEqual(chrome._state.calls, [['tabs.move', 21, { windowId: 1, index: -1 }], ['tabs.group', { tabIds: [21], groupId: 5 }]]);
    chrome._state.calls.length = 0;
    const same = await command(port, { id: 'gt2', name: 'groupTabWith', tabId: 12, anchorTabId: 11 });
    assert.equal(same.ok, true);
    assert.deepEqual(chrome._state.calls.map((c) => c[0]), ['tabs.group'], 'same window: no move');
  });

  await test('groupTabWith: unknown anchor is notFound, ungrouped anchor is an error', async () => {
    chrome._state.calls.length = 0;
    assert.deepEqual(await command(port, { id: 'gt3', name: 'groupTabWith', tabId: 21, anchorTabId: 4040 }), { type: 'reply', id: 'gt3', ok: false, error: 'notFound' });
    assert.deepEqual(await command(port, { id: 'gt4', name: 'groupTabWith', tabId: 21, anchorTabId: 12 }), { type: 'reply', id: 'gt4', ok: false, error: 'anchor tab is not in a group' });
    assert.deepEqual(await command(port, { id: 'gt5', name: 'groupTabWith', tabId: 4040, anchorTabId: 11 }), { type: 'reply', id: 'gt5', ok: false, error: 'tab 4040 is not in this profile' });
    assert.deepEqual(chrome._state.calls, [], 'nothing moved or grouped');
  });

  await test('ungroupTab ungroups a tab of this profile, notFound otherwise', async () => {
    chrome._state.calls.length = 0;
    assert.deepEqual(await command(port, { id: 'ug1', name: 'ungroupTab', tabId: 11 }), { type: 'reply', id: 'ug1', ok: true });
    assert.deepEqual(await command(port, { id: 'ug2', name: 'ungroupTab', tabId: 4040 }), { type: 'reply', id: 'ug2', ok: false, error: 'notFound' });
    assert.deepEqual(chrome._state.calls, [['tabs.ungroup', 11]]);
  });

  await test('reloadSelf replies with the version, then reloads', async () => {
    const r = await command(port, { id: 'rs1', name: 'reloadSelf' });
    assert.deepEqual(r, { type: 'reply', id: 'rs1', ok: true, version: '0.2.0' });
    assert.equal(chrome.runtime.reloaded, 0, 'not before the reply is out');
    await tick(250);
    assert.equal(chrome.runtime.reloaded, 1);
  });

  await test('errors come back as ok:false with a message', async () => {
    assert.deepEqual(await command(port, { id: 'c1', name: 'closeTab', tabId: 555 }), { type: 'reply', id: 'c1', ok: false, error: 'No tab with id: 555.' });
    assert.deepEqual(await command(port, { id: 'f1', name: 'focusAddressBar' }), { type: 'reply', id: 'f1', ok: false, error: 'not possible from an extension' });
    assert.deepEqual(await command(port, { id: 'u1', name: 'bogus' }), { type: 'reply', id: 'u1', ok: false, error: 'unknown command bogus' });
    assert.deepEqual(await command(port, { id: 'x1', name: 'closeTab' }), { type: 'reply', id: 'x1', ok: false, error: 'missing tabId' });
  });

  await test('changing the label resends hello and a snapshot with it', async () => {
    const before = port.sent.length;
    await chrome.storage.local.set({ profileLabel: '  Work  ' });
    await tick(100);
    const after = port.sent.slice(before);
    assert.ok(after.some((m) => m.type === 'hello' && m.profileLabel === 'Work'));
    assert.ok(after.some((m) => m.type === 'tabs' && m.profileLabel === 'Work'));
  });

  await test('reconnects with backoff after the host goes away', async () => {
    chrome._state.hostPresent = false;
    chrome.runtime.lastError = { message: 'Native host has exited.' };
    port.onDisconnect.fire();
    chrome.runtime.lastError = null;
    await tick(5);
    assert.equal(chrome._state.local.status.hostConnected, false);
    assert.equal(chrome._state.local.status.lastError, 'Native host has exited.');
    await tick(1100); // first retry after 1 s; host still missing
    assert.equal(chrome._ports.length, 2);
    await tick(50);
    assert.equal(chrome._state.local.status.lastError, 'Specified native messaging host not found.');
    chrome._state.hostPresent = true;
    await tick(2100); // second retry after 2 s succeeds
    assert.equal(chrome._ports.length, 3);
    await tick(20);
    assert.deepEqual(chrome._ports[2].sent.map((m) => m.type), ['hello', 'tabs', 'bookmarks', 'history']);
  });

  await test('incognito tabs are included when the extension is allowed there', async () => {
    chrome._state.incognitoAllowed = true;
    const p = chrome._ports[2];
    const before = p.sent.length;
    chrome.tabs.onCreated.fire({});
    await tick(100);
    const snap = p.sent.slice(before).find((m) => m.type === 'tabs');
    assert.ok(snap.tabs.some((t) => t.tabId === 31 && t.incognito === true));
  });

  console.log(`\n${passed} passed`);
  process.exit(0);
})().catch((e) => {
  console.error('FAILED:', e);
  process.exit(1);
});
