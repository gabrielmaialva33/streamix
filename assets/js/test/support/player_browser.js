import { installPlaybackIntent } from "../../player/playback_intent.js";
import { clock } from "./playback_clock.js";

// Only browser boundaries are faked. The player, intent, preferences, recovery,
// presentation and composition modules are imported normally by Node.
export function playerBrowser(t, { intent = null, streamType = "hls" } = {}) {
  const timerApi = clock();
  const writes = [];
  const values = new Map();
  const listeners = new Map();
  const storage = {
    getItem: (key) => values.get(key) ?? null,
    setItem(key, value) {
      values.set(key, value);
      writes.push([key, value]);
    },
    removeItem: (key) => values.delete(key),
  };
  const document = {
    createElement: () => ({ canPlayType: () => "", getContext: () => null }),
    querySelector: () => null,
    addEventListener: (type, callback) => listeners.set(type, callback),
    removeEventListener: (type) => listeners.delete(type),
  };
  const navigator = { userAgent: "fixture", platform: "test", maxTouchPoints: 0 };
  const window = { document, navigator, innerWidth: 1280, matchMedia: () => ({ matches: false }) };
  for (const [name, value] of Object.entries({
    window,
    document,
    navigator,
    localStorage: storage,
  })) {
    const previous = Object.getOwnPropertyDescriptor(globalThis, name);
    Object.defineProperty(globalThis, name, { configurable: true, writable: true, value });
    t.after(() => {
      if (previous) Object.defineProperty(globalThis, name, previous);
      else delete globalThis[name];
    });
  }
  t.mock.method(globalThis, "setTimeout", timerApi.setTimeout);
  t.mock.method(globalThis, "clearTimeout", timerApi.clearTimeout);
  t.mock.method(performance, "now", timerApi.now);
  const disposeIntent = installPlaybackIntent({
    documentRef: document,
    windowRef: window,
    warm() {},
  });
  t.after(disposeIntent);
  if (intent) {
    const anchor = {
      dataset: { providerId: intent.providerId, streamType },
      closest(selector) {
        return selector === "#video-player-container" ? null : this;
      },
      querySelector: () => null,
      getAttribute: () => null,
    };
    listeners.get("click")({ target: anchor, button: 0 });
  }
  const root = { dataset: { streamType }, querySelector: () => null };
  const learned = () =>
    writes
      .filter(([key]) => key === "streamix_device_compat")
      .map(([, value]) => JSON.parse(value));
  return { timerApi, root, storage, learned };
}
