'use strict';

const input = document.getElementById('label');
const statusEl = document.getElementById('status');

function render(status) {
  statusEl.className = '';
  if (!status) {
    statusEl.textContent = 'Checking…';
  } else if (status.hostConnected && status.appConnected) {
    statusEl.className = 'ok';
    statusEl.textContent = 'Connected to Lightspeed.';
  } else if (status.hostConnected) {
    statusEl.className = 'warn';
    statusEl.textContent = 'Lightspeed is installed but not running. Open Lightspeed and this will connect by itself.';
  } else {
    statusEl.className = 'bad';
    statusEl.textContent =
      'Not connected to Lightspeed. Open Lightspeed and turn on Chrome in its settings.' +
      (status.lastError ? ` (Chrome says: ${status.lastError})` : '');
  }
}

chrome.storage.local.get(['profileLabel', 'status']).then((got) => {
  input.value = got.profileLabel || '';
  render(got.status);
});

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'local' && changes.status) render(changes.status.newValue);
});

function save() {
  chrome.storage.local.set({ profileLabel: input.value.trim().slice(0, 40) });
}
document.getElementById('save').addEventListener('click', save);
input.addEventListener('keydown', (e) => { if (e.key === 'Enter') save(); });
