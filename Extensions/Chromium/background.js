// SoundTracker Tabs: reports tabs that play audio to the SoundTracker app and applies
// its mute and volume commands. Volume is applied inside the page by volume-main.js. Talks to the app through the native messaging host
// "com.soundtracker.tabs", which SoundTracker registers on every launch.

const HOST = "com.soundtracker.tabs";
const RECONNECT_ALARM = "soundtracker-reconnect";

let port = null;
let lastSent = null;
let sendTimer = null;
// Tabs that were audible at some point. A muted tab stays listed so it can be unmuted.
let seenAudible = new Set();
// Tab ID → volume (0...1). Kept until the tab closes, across navigations.
let volumes = new Map();
const ready = chrome.storage.session.get(["seenAudible", "volumes"]).then((stored) => {
  seenAudible = new Set(stored.seenAudible ?? []);
  volumes = new Map(stored.volumes ?? []);
});

function connect() {
  if (port) return;
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch (error) {
    port = null;
    return; // the alarm retries
  }
  port.onMessage.addListener(onHostMessage);
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError; // host missing or app quit; the alarm retries
    port = null;
    lastSent = null;
  });
  lastSent = null;
  scheduleSend();
}

async function onHostMessage(message) {
  if (message?.type === "setMuted" && Number.isInteger(message.tabId)) {
    seenAudible.add(message.tabId);
    saveSeen();
    try {
      await chrome.tabs.update(message.tabId, { muted: Boolean(message.muted) });
    } catch (error) {
      // Tab closed in the meantime.
    }
    scheduleSend();
  } else if (message?.type === "setVolume" && Number.isInteger(message.tabId) && Number.isFinite(message.volume)) {
    await ready;
    const volume = Math.min(Math.max(message.volume, 0), 1);
    if (volume === 1) volumes.delete(message.tabId);
    else volumes.set(message.tabId, volume);
    seenAudible.add(message.tabId);
    saveSeen();
    saveVolumes();
    queueVolume(message.tabId);
    scheduleSend();
  }
}

// A dragged slider sends many updates; only the latest one per tab is delivered.
const pendingVolume = new Set();
let volumeTimer = null;

function queueVolume(tabId) {
  pendingVolume.add(tabId);
  if (volumeTimer) return;
  volumeTimer = setTimeout(() => {
    volumeTimer = null;
    const tabIds = [...pendingVolume];
    pendingVolume.clear();
    for (const id of tabIds) deliverVolume(id);
  }, 30);
}

async function deliverVolume(tabId) {
  const message = { type: "soundtracker-volume", volume: volumes.get(tabId) ?? 1 };
  try {
    await chrome.tabs.sendMessage(tabId, message);
  } catch (error) {
    // No content script: the tab was open before the extension was installed or
    // reloaded. Inject it now; volume-bridge.js asks for the volume once it runs.
    await injectVolumeScripts(tabId);
  }
}

async function injectVolumeScripts(tabId) {
  try {
    await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      files: ["volume-main.js"],
      world: "MAIN",
      injectImmediately: true,
    });
    await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      files: ["volume-bridge.js"],
      injectImmediately: true,
    });
  } catch (error) {
    // Pages extensions can't touch (chrome://, the Web Store) or a closed tab.
  }
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message?.type !== "soundtracker-get-volume" || sender.tab?.id === undefined) return;
  ready.then(() => sendResponse({ volume: volumes.get(sender.tab.id) ?? 1 }));
  return true; // responds asynchronously
});

function scheduleSend() {
  if (sendTimer) return;
  sendTimer = setTimeout(() => {
    sendTimer = null;
    sendTabs();
  }, 150);
}

async function sendTabs() {
  await ready;
  if (!port) return;
  const tabs = await chrome.tabs.query({});
  let seenChanged = false;
  for (const tab of tabs) {
    if (tab.audible && !seenAudible.has(tab.id)) {
      seenAudible.add(tab.id);
      seenChanged = true;
    }
  }
  if (seenChanged) saveSeen();

  const payload = tabs
    // A tab the user muted or turned down stays listed after it goes quiet.
    .filter((tab) => tab.audible ||
      (seenAudible.has(tab.id) && (tab.mutedInfo?.muted || volumes.has(tab.id))))
    .map((tab) => ({
      id: tab.id,
      title: tab.title ?? "",
      url: tab.url ?? tab.pendingUrl ?? "",
      audible: Boolean(tab.audible),
      muted: Boolean(tab.mutedInfo?.muted),
      volume: volumes.get(tab.id) ?? 1,
    }));
  const message = { type: "tabs", tabs: payload };
  const encoded = JSON.stringify(message);
  if (encoded === lastSent) return;
  try {
    port.postMessage(message);
    lastSent = encoded;
  } catch (error) {
    port = null;
  }
}

function saveSeen() {
  chrome.storage.session.set({ seenAudible: [...seenAudible] });
}

function saveVolumes() {
  chrome.storage.session.set({ volumes: [...volumes] });
}

chrome.tabs.onUpdated.addListener((tabId, change) => {
  if ("audible" in change || "mutedInfo" in change || "title" in change || "url" in change) {
    scheduleSend();
  }
});

chrome.tabs.onRemoved.addListener((tabId) => {
  if (seenAudible.delete(tabId)) saveSeen();
  if (volumes.delete(tabId)) saveVolumes();
  scheduleSend();
});

chrome.tabs.onReplaced.addListener((addedTabId, removedTabId) => {
  if (seenAudible.delete(removedTabId)) saveSeen();
  // Prerendered page swapped in: keep the volume.
  if (volumes.has(removedTabId)) {
    volumes.set(addedTabId, volumes.get(removedTabId));
    volumes.delete(removedTabId);
    saveVolumes();
    queueVolume(addedTabId);
  }
  scheduleSend();
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === RECONNECT_ALARM) connect();
});

// An open native port keeps the service worker alive. While SoundTracker isn't running
// the host keeps retrying the app on its own, so this alarm only matters when the host
// itself is missing (app not installed or never launched).
chrome.alarms.create(RECONNECT_ALARM, { periodInMinutes: 1 });
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();
