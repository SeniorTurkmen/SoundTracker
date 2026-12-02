// SoundTracker Tabs, page side. Runs in the page's own JavaScript world at document_start
// so it can scale every sound the page makes:
//
// - <audio> / <video>: the element's real volume becomes (volume the page asked for) × gain.
//   The page keeps reading and writing the volume it asked for.
// - Web Audio: each AudioContext's `destination` is replaced by a GainNode that feeds the
//   real destination.
//
// The gain arrives from volume-bridge.js (isolated world) as a DOM event.

(() => {
  const FLAG = Symbol.for("soundtracker.tabVolume");
  if (window[FLAG]) return; // injected twice (install-time injection + content script)
  window[FLAG] = true;

  let gain = 1;

  // MARK: Media elements

  const volumeDescriptor = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "volume");
  const nativeGetVolume = volumeDescriptor.get;
  const nativeSetVolume = volumeDescriptor.set;
  const requested = new WeakMap(); // element → volume the page asked for
  const elements = new Set(); // WeakRefs of elements seen so far
  const tracked = new WeakSet();
  const routedToWebAudio = new WeakSet(); // gain is applied by the context instead

  function track(element) {
    if (tracked.has(element)) return;
    tracked.add(element);
    if (!requested.has(element)) requested.set(element, nativeGetVolume.call(element));
    elements.add(new WeakRef(element));
    apply(element);
  }

  function apply(element) {
    const want = requested.get(element) ?? 1;
    const effective = routedToWebAudio.has(element) ? want : want * gain;
    try {
      if (Math.abs(nativeGetVolume.call(element) - effective) > 1e-4) nativeSetVolume.call(element, effective);
    } catch (error) {
      // Detached or otherwise unusable element.
    }
  }

  Object.defineProperty(HTMLMediaElement.prototype, "volume", {
    configurable: true,
    enumerable: volumeDescriptor.enumerable,
    get() {
      return requested.has(this) ? requested.get(this) : nativeGetVolume.call(this);
    },
    set(value) {
      nativeSetVolume.call(this, value); // throws for out-of-range values, like the original
      requested.set(this, Number(value));
      track(this);
      apply(this);
    },
  });

  const nativePlay = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function play(...args) {
    track(this);
    return nativePlay.apply(this, args);
  };

  // Elements that start on their own (autoplay) never call play().
  document.addEventListener("play", (event) => {
    if (event.target instanceof HTMLMediaElement) track(event.target);
  }, true);

  function applyAll() {
    for (const element of document.querySelectorAll("audio, video")) track(element);
    for (const ref of elements) {
      const element = ref.deref();
      if (element) apply(element);
      else elements.delete(ref);
    }
  }

  // MARK: Web Audio

  const RealContext = window.AudioContext;
  const destinationDescriptor = RealContext &&
    Object.getOwnPropertyDescriptor(BaseAudioContext.prototype, "destination");
  const contextGains = new Map(); // WeakRef(context) → GainNode
  const gainByContext = new WeakMap();

  if (RealContext && destinationDescriptor?.get) {
    const nativeDestination = destinationDescriptor.get;
    // Only live playback contexts; OfflineAudioContext renders to a buffer.
    Object.defineProperty(RealContext.prototype, "destination", {
      configurable: true,
      enumerable: destinationDescriptor.enumerable,
      get() {
        let node = gainByContext.get(this);
        if (!node) {
          const real = nativeDestination.call(this);
          node = this.createGain();
          node.gain.value = gain;
          node.connect(real);
          // Pages read these from the destination to size their graph.
          for (const key of ["maxChannelCount"]) {
            Object.defineProperty(node, key, { get: () => real[key] });
          }
          for (const key of ["channelCount", "channelCountMode", "channelInterpretation"]) {
            Object.defineProperty(node, key, {
              get: () => real[key],
              set: (value) => { real[key] = value; },
            });
          }
          gainByContext.set(this, node);
          contextGains.set(new WeakRef(this), node);
        }
        return node;
      },
    });

    const nativeCreateSource = BaseAudioContext.prototype.createMediaElementSource;
    if (nativeCreateSource) {
      RealContext.prototype.createMediaElementSource = function createMediaElementSource(element) {
        routedToWebAudio.add(element);
        track(element);
        apply(element);
        return nativeCreateSource.call(this, element);
      };
    }
  }

  function applyContexts() {
    for (const [ref, node] of contextGains) {
      const context = ref.deref();
      if (!context || context.state === "closed") {
        contextGains.delete(ref);
        continue;
      }
      // A short ramp avoids clicks while a slider is dragged.
      node.gain.setTargetAtTime(gain, context.currentTime, 0.015);
    }
  }

  // MARK: Messages from volume-bridge.js

  document.addEventListener("soundtracker-volume", (event) => {
    const value = Number(event.detail);
    if (!Number.isFinite(value)) return;
    gain = Math.min(Math.max(value, 0), 1);
    applyAll();
    applyContexts();
  });
  document.dispatchEvent(new CustomEvent("soundtracker-ready"));
})();
