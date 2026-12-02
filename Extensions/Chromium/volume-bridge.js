// SoundTracker Tabs, isolated side. Asks the service worker for this tab's volume and
// hands it to volume-main.js, which runs in the page's world and has no extension APIs.

(() => {
  const FLAG = "__soundTrackerVolumeBridge";
  if (globalThis[FLAG]) return; // injected twice
  globalThis[FLAG] = true;

  let volume = 1;

  function forward() {
    document.dispatchEvent(new CustomEvent("soundtracker-volume", { detail: volume }));
  }

  // volume-main.js may load after this script; it announces itself.
  document.addEventListener("soundtracker-ready", forward);

  chrome.runtime.onMessage.addListener((message) => {
    if (message?.type === "soundtracker-volume" && Number.isFinite(message.volume)) {
      volume = message.volume;
      forward();
    }
  });

  chrome.runtime.sendMessage({ type: "soundtracker-get-volume" }).then((reply) => {
    if (Number.isFinite(reply?.volume)) {
      volume = reply.volume;
      if (volume !== 1) forward();
    }
  }).catch(() => {
    // Extension reloaded; this frame is orphaned.
  });
})();
