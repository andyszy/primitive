// Primitive Helper: pushes this profile's tabs, bookmarks and history to the
// Primitive app through the native messaging host, and runs the commands it sends back.
//
// Wire messages (extension -> host -> app), every one tagged with profileInstanceId:
//   hello, tabs, bookmarks, history, reply
// Host -> extension:
//   hostStatus {appConnected}, command {id, name, ...args}
// Full description: ../PROTOCOL.md

'use strict';

const HOST_NAME = 'com.useprimitive.chrome';
const PROTOCOL_VERSION = 1;
const SNAPSHOT_DEBOUNCE_MS = 50;
const HISTORY_DEBOUNCE_MS = 5000;
const BOOKMARKS_DEBOUNCE_MS = 2000;
const HISTORY_DAYS = 90;
const HISTORY_MAX = 3000;
const BACKOFF_MIN_MS = 1000;
const BACKOFF_MAX_MS = 60000;
const KEEPALIVE_ALARM = 'primitive-keepalive';
const HISTORY_ALARM = 'primitive-history';

let port = null;
let backoffMs = BACKOFF_MIN_MS;
let reconnectTimer = null;
let settings = null; // {profileInstanceId, profileLabel}
let settingsPromise = null;
let lastFocusedAt = null; // ms since epoch when a window of this profile last took focus
let lastFocusedWindowId = null; // last focused normal window
let snapshotTimer = null;
let appConnected = false;

// ---------------------------------------------------------------- settings

function randomId() {
  if (globalThis.crypto && typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  return 'p-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2);
}

function cleanLabel(label, fallback) {
  const s = typeof label === 'string' ? label.trim().slice(0, 40) : '';
  return s || fallback || 'Chrome';
}

// The Google account this Chrome profile is signed in to, so two profiles' tabs can be told
// apart ("sam@acme.dev" vs "sam@example.com"). Empty when not signed in.
async function profileEmail() {
  try {
    if (!chrome.identity || !chrome.identity.getProfileUserInfo) return '';
    const info = await chrome.identity.getProfileUserInfo({ accountStatus: 'ANY' });
    return (info && typeof info.email === 'string') ? info.email.trim() : '';
  } catch (e) {
    return '';
  }
}

async function loadSettings() {
  const got = await chrome.storage.local.get(['profileInstanceId', 'profileLabel']);
  let id = got.profileInstanceId;
  if (typeof id !== 'string' || !id) {
    id = randomId();
    await chrome.storage.local.set({ profileInstanceId: id });
  }
  // A label set in the options page wins; otherwise the profile's Google account.
  const email = await profileEmail();
  settings = { profileInstanceId: id, profileEmail: email, profileLabel: cleanLabel(got.profileLabel, email) };
  return settings;
}

function ensureSettings() {
  if (settings) return Promise.resolve(settings);
  if (!settingsPromise) settingsPromise = loadSettings().finally(() => { settingsPromise = null; });
  return settingsPromise;
}

async function setStatus(patch) {
  const prev = (await chrome.storage.local.get('status')).status || {};
  await chrome.storage.local.set({ status: { ...prev, ...patch, at: Date.now() } });
}

// ---------------------------------------------------------------- connection

function post(message) {
  if (!port) return false;
  try {
    port.postMessage(message);
    return true;
  } catch (e) {
    return false;
  }
}

async function connect() {
  if (port) return;
  clearTimeout(reconnectTimer);
  reconnectTimer = null;
  await ensureSettings();
  if (port) return;
  let p;
  try {
    p = chrome.runtime.connectNative(HOST_NAME);
  } catch (e) {
    scheduleReconnect(String(e && e.message || e));
    return;
  }
  port = p;
  p.onMessage.addListener((msg) => { onHostMessage(msg); });
  p.onDisconnect.addListener(() => {
    const err = chrome.runtime.lastError ? chrome.runtime.lastError.message : 'disconnected';
    if (port === p) port = null;
    appConnected = false;
    scheduleReconnect(err);
  });
  // The open port keeps the service worker alive (Chrome 105+). Send the full state now.
  await sendHello();
  await sendTabsNow();
  await sendBookmarks();
  await sendHistory();
}

function scheduleReconnect(error) {
  setStatus({ hostConnected: false, appConnected: false, lastError: error || null });
  if (reconnectTimer) return;
  const wait = backoffMs;
  backoffMs = Math.min(backoffMs * 2, BACKOFF_MAX_MS);
  reconnectTimer = setTimeout(() => { reconnectTimer = null; connect(); }, wait);
}

function onHostMessage(msg) {
  if (!msg || typeof msg !== 'object') return;
  // Any message proves the host runs; reset the backoff.
  backoffMs = BACKOFF_MIN_MS;
  if (msg.type === 'hostStatus') {
    appConnected = !!msg.appConnected;
    setStatus({ hostConnected: true, appConnected, lastError: null });
    return;
  }
  if (msg.type === 'command') {
    handleCommand(msg).then((reply) => post(reply));
  }
}

// ---------------------------------------------------------------- state messages

function base(type) {
  return {
    type,
    v: PROTOCOL_VERSION,
    profileInstanceId: settings.profileInstanceId,
    profileLabel: settings.profileLabel,
    sentAt: Date.now(),
  };
}

async function sendHello() {
  await ensureSettings();
  const incognitoAllowed = await chrome.extension.isAllowedIncognitoAccess();
  post({
    ...base('hello'),
    profileEmail: settings.profileEmail || undefined,
    extensionVersion: chrome.runtime.getManifest().version,
    incognitoAllowed,
  });
}

function scheduleSnapshot() {
  if (snapshotTimer) return;
  snapshotTimer = setTimeout(() => { snapshotTimer = null; sendTabsNow(); }, SNAPSHOT_DEBOUNCE_MS);
}

async function buildTabsMessage() {
  await ensureSettings();
  const incognitoAllowed = await chrome.extension.isAllowedIncognitoAccess();
  const wins = await chrome.windows.getAll({ populate: true, windowTypes: ['normal', 'popup', 'app'] });
  const windows = [];
  const tabs = [];
  let focusedWindowId = null;
  for (const w of wins) {
    if (w.incognito && !incognitoAllowed) continue;
    if (w.focused) focusedWindowId = w.id;
    windows.push({ windowId: w.id, focused: !!w.focused, type: w.type, state: w.state, incognito: !!w.incognito });
    for (const t of w.tabs || []) {
      if (t.incognito && !incognitoAllowed) continue;
      if (t.id === undefined || t.id === chrome.tabs.TAB_ID_NONE) continue;
      tabs.push({
        tabId: t.id,
        windowId: t.windowId,
        index: t.index,
        title: t.title || '',
        url: t.url || t.pendingUrl || '',
        favIconUrl: t.favIconUrl || null,
        active: !!t.active,
        pinned: !!t.pinned,
        audible: !!t.audible,
        incognito: !!t.incognito,
        lastAccessed: typeof t.lastAccessed === 'number' ? t.lastAccessed : null,
        groupId: typeof t.groupId === 'number' ? t.groupId : -1,
      });
    }
  }
  if (focusedWindowId !== null) {
    const fw = windows.find((w) => w.windowId === focusedWindowId);
    if (fw && fw.type === 'normal') lastFocusedWindowId = focusedWindowId;
    if (lastFocusedAt === null) lastFocusedAt = Date.now();
  }
  if (lastFocusedWindowId !== null && !windows.some((w) => w.windowId === lastFocusedWindowId)) {
    lastFocusedWindowId = null;
  }
  return {
    ...base('tabs'),
    focusedWindowId,
    lastFocusedWindowId,
    lastFocusedAt,
    windows,
    tabs,
  };
}

async function sendTabsNow() {
  if (!port) return;
  post(await buildTabsMessage());
}

function flattenBookmarks(nodes, out) {
  for (const n of nodes) {
    if (n.url) out.push({ title: n.title || '', url: n.url });
    if (n.children) flattenBookmarks(n.children, out);
  }
  return out;
}

async function sendBookmarks() {
  if (!port) return;
  await ensureSettings();
  const tree = await chrome.bookmarks.getTree();
  post({ ...base('bookmarks'), items: flattenBookmarks(tree, []) });
}

async function sendHistory() {
  if (!port) return;
  await ensureSettings();
  const startTime = Date.now() - HISTORY_DAYS * 24 * 3600 * 1000;
  const results = await chrome.history.search({ text: '', startTime, maxResults: HISTORY_MAX });
  const items = results
    .filter((h) => h.url)
    .map((h) => ({
      title: h.title || '',
      url: h.url,
      lastVisitTime: typeof h.lastVisitTime === 'number' ? h.lastVisitTime : null,
      visitCount: h.visitCount || 0,
      typedCount: h.typedCount || 0,
    }));
  post({ ...base('history'), items });
}

// Trailing debounce: runs fn once, ms after the last call.
function debounced(ms, fn) {
  let timer = null;
  return () => {
    clearTimeout(timer);
    timer = setTimeout(() => { timer = null; fn(); }, ms);
  };
}
const scheduleHistory = debounced(HISTORY_DEBOUNCE_MS, sendHistory);
const scheduleBookmarks = debounced(BOOKMARKS_DEBOUNCE_MS, sendBookmarks);

// ---------------------------------------------------------------- commands

async function lastFocusedNormalWindow() {
  try {
    const w = await chrome.windows.getLastFocused({ windowTypes: ['normal'] });
    if (w && w.type === 'normal') return w;
  } catch (e) {
    // No normal window at all.
  }
  return null;
}

async function activeTabOfLastFocusedWindow() {
  const w = await lastFocusedNormalWindow();
  if (!w) return null;
  const [tab] = await chrome.tabs.query({ active: true, windowId: w.id });
  return tab || null;
}

function needNumber(msg, key) {
  if (typeof msg[key] !== 'number') throw new Error(`missing ${key}`);
  return msg[key];
}

function needString(msg, key) {
  if (typeof msg[key] !== 'string' || !msg[key]) throw new Error(`missing ${key}`);
  return msg[key];
}

async function tabOrNull(tabId) {
  try {
    return await chrome.tabs.get(tabId);
  } catch (e) {
    return null;
  }
}

async function runCommand(msg) {
  switch (msg.name) {
    case 'activateTab': {
      const tabId = needNumber(msg, 'tabId');
      const tab = await chrome.tabs.update(tabId, { active: true });
      const windowId = typeof msg.windowId === 'number' ? msg.windowId : tab.windowId;
      await chrome.windows.update(windowId, { focused: true });
      return {};
    }
    case 'navigateActiveTab': {
      const url = needString(msg, 'url');
      const tab = await activeTabOfLastFocusedWindow();
      if (!tab) {
        await chrome.windows.create({ url, focused: true, type: 'normal' });
        return {};
      }
      await chrome.tabs.update(tab.id, { url });
      await chrome.windows.update(tab.windowId, { focused: true });
      return {};
    }
    case 'openTab': {
      const url = needString(msg, 'url');
      const active = msg.active !== false;
      const w = await lastFocusedNormalWindow();
      if (!w) {
        await chrome.windows.create({ url, focused: active, type: 'normal' });
        return {};
      }
      const tab = await chrome.tabs.create({ url, active, windowId: w.id });
      if (active) await chrome.windows.update(w.id, { focused: true });
      return { tabId: tab && typeof tab.id === 'number' ? tab.id : null, windowId: w.id };
    }
    case 'closeTab': {
      await chrome.tabs.remove(needNumber(msg, 'tabId'));
      return {};
    }
    case 'moveTabToNewWindow': {
      // windows.create accepts tabId with any CreateType; the docs list no restriction on
      // combining tabId with type 'popup'. A popup window has no tab strip or address bar.
      const tabId = needNumber(msg, 'tabId');
      const w = await chrome.windows.create({ tabId, type: msg.popup ? 'popup' : 'normal', focused: true });
      return { windowId: w ? w.id : null };
    }
    case 'moveTabToWindow': {
      const tabId = needNumber(msg, 'tabId');
      const windowId = needNumber(msg, 'windowId');
      await chrome.tabs.move(tabId, { windowId, index: -1 });
      await chrome.tabs.update(tabId, { active: true });
      await chrome.windows.update(windowId, { focused: true });
      return {};
    }
    case 'getActiveTab': {
      const tab = await activeTabOfLastFocusedWindow();
      if (!tab) return { tab: null };
      return { tab: { tabId: tab.id, windowId: tab.windowId, title: tab.title || '', url: tab.url || tab.pendingUrl || '' } };
    }
    case 'resync': {
      await sendHello();
      await sendTabsNow();
      await sendBookmarks();
      await sendHistory();
      return {};
    }
    case 'groupTabWith': {
      // Commands are sent to every connected profile; only the one that has the anchor acts.
      const tabId = needNumber(msg, 'tabId');
      const anchorTabId = needNumber(msg, 'anchorTabId');
      const anchor = await tabOrNull(anchorTabId);
      if (!anchor) throw new Error('notFound');
      if (typeof anchor.groupId !== 'number' || anchor.groupId === -1) throw new Error('anchor tab is not in a group');
      const tab = await tabOrNull(tabId);
      if (!tab) throw new Error(`tab ${tabId} is not in this profile`);
      if (tab.windowId !== anchor.windowId) {
        // tabs.move keeps the moved tab inactive in its new window.
        await chrome.tabs.move(tabId, { windowId: anchor.windowId, index: -1 });
      }
      // chrome.tabs.group needs no tabGroups permission.
      const groupId = await chrome.tabs.group({ tabIds: [tabId], groupId: anchor.groupId });
      return { groupId, windowId: anchor.windowId };
    }
    case 'ungroupTab': {
      const tabId = needNumber(msg, 'tabId');
      if (!(await tabOrNull(tabId))) throw new Error('notFound');
      await chrome.tabs.ungroup(tabId);
      return {};
    }
    case 'reloadSelf': {
      // Reply first; the reload ends this worker and the new code reconnects on its own.
      setTimeout(() => chrome.runtime.reload(), 200);
      return { version: chrome.runtime.getManifest().version };
    }
    case 'focusAddressBar':
      // No extension API can focus the omnibox.
      throw new Error('not possible from an extension');
    default:
      throw new Error(`unknown command ${String(msg.name)}`);
  }
}

async function handleCommand(msg) {
  const id = msg.id;
  try {
    const extra = await runCommand(msg);
    return { type: 'reply', id, ok: true, ...extra };
  } catch (e) {
    return { type: 'reply', id, ok: false, error: String((e && e.message) || e) };
  }
}

// ---------------------------------------------------------------- events
// Listeners are registered synchronously at top level so Chrome can wake the worker for them.

for (const ev of [
  chrome.tabs.onCreated,
  chrome.tabs.onRemoved,
  chrome.tabs.onActivated,
  chrome.tabs.onMoved,
  chrome.tabs.onAttached,
  chrome.tabs.onDetached,
  chrome.tabs.onReplaced,
  chrome.windows.onCreated,
  chrome.windows.onRemoved,
]) {
  ev.addListener(() => { connectIfNeeded(); scheduleSnapshot(); });
}

chrome.tabs.onUpdated.addListener((tabId, changeInfo) => {
  if (
    'title' in changeInfo || 'url' in changeInfo || 'favIconUrl' in changeInfo || 'status' in changeInfo ||
    'pinned' in changeInfo || 'audible' in changeInfo || 'groupId' in changeInfo
  ) {
    connectIfNeeded();
    scheduleSnapshot();
  }
});

chrome.windows.onFocusChanged.addListener((windowId) => {
  if (windowId !== chrome.windows.WINDOW_ID_NONE) {
    lastFocusedAt = Date.now();
    chrome.storage.session.set({ lastFocusedAt }).catch(() => {});
  }
  connectIfNeeded();
  scheduleSnapshot();
});

chrome.windows.onBoundsChanged.addListener(() => scheduleSnapshot());

chrome.history.onVisited.addListener(() => scheduleHistory());
chrome.history.onVisitRemoved.addListener(() => scheduleHistory());

for (const ev of [chrome.bookmarks.onCreated, chrome.bookmarks.onRemoved, chrome.bookmarks.onChanged, chrome.bookmarks.onMoved]) {
  ev.addListener(() => scheduleBookmarks());
}

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === KEEPALIVE_ALARM) connectIfNeeded();
  else if (alarm.name === HISTORY_ALARM) sendHistory();
});

chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !changes.profileLabel) return;
  if (settings) settings.profileLabel = cleanLabel(changes.profileLabel.newValue, settings.profileEmail);
  sendHello();
  scheduleSnapshot();
});

chrome.runtime.onStartup.addListener(() => connectIfNeeded());
chrome.runtime.onInstalled.addListener(() => connectIfNeeded());

function connectIfNeeded() {
  if (!port && !reconnectTimer) connect();
}

async function init() {
  // Alarms re-wake a worker that Chrome stopped; 30 s is the shortest period allowed.
  chrome.alarms.create(KEEPALIVE_ALARM, { periodInMinutes: 0.5 });
  chrome.alarms.create(HISTORY_ALARM, { periodInMinutes: 10 });
  try {
    const s = await chrome.storage.session.get('lastFocusedAt');
    if (typeof s.lastFocusedAt === 'number') lastFocusedAt = s.lastFocusedAt;
  } catch (e) {
    // storage.session unavailable; keep null.
  }
  const w = await lastFocusedNormalWindow();
  if (w) lastFocusedWindowId = w.id;
  await connect();
}

init();

// The toolbar icon (in Chrome's extensions menu, unpinned by default) opens the
// options page, which shows whether Primitive is connected.
chrome.action.onClicked.addListener(() => chrome.runtime.openOptionsPage());
