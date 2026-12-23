import assert from "node:assert/strict";
import { getEventListeners } from "node:events";
import test from "node:test";
import { detectAudioIssue } from "../media/audio_diagnostics.js";
import { ENGINE_ID, ENGINE_SELECTION } from "../player/engine_contract.js";
import {
  createNativeEngineActivation,
  NATIVE_ENGINE_ACTIVATION_HOST_METHODS,
  NATIVE_PLAYBACK_MESSAGES,
  NATIVE_RECONNECT_DELAYS_MS,
} from "../player/native_engine_activation.js";
import { clock } from "./support/playback_clock.js";

const silentLogger = { debug() {}, error() {}, info() {}, warn() {} };

class FakeVideo extends EventTarget {
  constructor() {
    super();
    this.currentTime = 0;
    this.error = null;
    this.paused = true;
    this.readyState = 0;
    this.playCalls = 0;
    this.playError = null;
  }

  play() {
    this.playCalls += 1;
    if (this.playError) return Promise.reject(this.playError);
    this.paused = false;
    return Promise.resolve();
  }
}

function createTimerApi() {
  const timers = new Map();
  let nextId = 1;
  return {
    setTimeout(callback, delay) {
      const id = nextId++;
      timers.set(id, { callback, delay });
      return id;
    },
    clearTimeout(id) {
      timers.delete(id);
    },
    pending() {
      return [...timers.values()].map((timer) => timer.delay);
    },
    async fire(delay) {
      for (const [id, timer] of [...timers.entries()]) {
        if (timer.delay !== delay) continue;
        timers.delete(id);
        await timer.callback();
      }
    },
  };
}

function createHarness({ state: stateOverrides = {}, hostOverrides = {}, deps = {} } = {}) {
  const video = new FakeVideo();
  const timerApi = createTimerApi();
  const calls = {
    audioProbes: 0,
    configured: [],
    engines: [],
    errors: [],
    externalSubtitles: [],
    lifecycle: [],
    loaded: [],
    presentation: [],
    probes: 0,
    recorded: [],
    registered: [],
    scheduled: [],
    successes: [],
    suppressed: [],
    syncedPiP: 0,
    touchControls: [],
    tryAVPlayer: 0,
  };
  const state = {
    avPlayerAttempted: false,
    bufferManager: null,
    contentType: "vod",
    destroyed: false,
    lifecycleLogs: true,
    nativeEngine: null,
    resumeTime: 0,
    sessionId: 9,
    sourceType: "xtream",
    streamType: "mp4",
    switchingToAVPlayer: false,
    usingAVPlayer: false,
    audioIssue: false,
    ...stateOverrides,
  };
  const host = {
    getContentType: () => state.contentType,
    getCurrentUrl: () => "https://example.test/movie.mp4",
    getNativeBufferManager: () => state.bufferManager,
    getNativeBufferingController: () => ({ prepareSeek() {} }),
    getNativePlaybackEngine: () => state.nativeEngine,
    getPresentation: () => ({
      hideError: () => calls.presentation.push("hideError"),
      hideLoading: () => calls.presentation.push("hideLoading"),
      keepControlsVisible: () => calls.presentation.push("keepControlsVisible"),
      showLoading: () => calls.presentation.push("showLoading"),
      showAutoplayBlocked: () => calls.presentation.push("showAutoplayBlocked"),
      showResumeToast: (time) => calls.presentation.push(["showResumeToast", time]),
    }),
    getSessionId: () => state.sessionId,
    getSourceType: () => state.sourceType,
    getProviderId: () => "3",
    getStreamType: () => state.streamType,
    getVideo: () => video,
    isAVPlayerAttempted: () => state.avPlayerAttempted,
    isDestroyed: () => state.destroyed,
    isSessionCurrent: (sessionId) => sessionId === state.sessionId,
    isSwitchingToAVPlayer: () => state.switchingToAVPlayer,
    isUsingAVPlayer: () => state.usingAVPlayer,
    lifecycleLogsEnabled: () => state.lifecycleLogs,
    loadNativeExternalSubtitle: (sessionId) => calls.externalSubtitles.push(sessionId),
    probeMetadataInBackground: () => {
      calls.probes += 1;
    },
    recordPlaybackError: () => {
      calls.recorded.push("error");
    },
    registerMediaElementEngine: (engineId, engine, options) => {
      calls.registered.push([engineId, options]);
      state.nativeEngine = {
        id: engineId,
        engine,
        load: (url) => calls.loaded.push(url),
        play: () => video.play(),
      };
      return state.nativeEngine;
    },
    reportLifecycle: (stage, extra) => calls.lifecycle.push([stage, extra]),
    setNativeBufferManager: (manager) => {
      state.bufferManager = manager;
    },
    setNativePlaybackEventsSuppressed: (value) => calls.suppressed.push(value),
    setNativeTouchControls: (enabled) => calls.touchControls.push(enabled),
    showPlaybackError: (message) => calls.errors.push(message),
    syncPiPAvailability: () => {
      calls.syncedPiP += 1;
    },
    takeResumeTime: (fallback = 0) => state.resumeTime || fallback,
    tryAVPlayerFallback: () => {
      calls.tryAVPlayer += 1;
    },
    ...hostOverrides,
  };
  const activation = createNativeEngineActivation({
    host,
    logger: silentLogger,
    dependencies: {
      isMediaMissing: async () => Boolean(state.mediaMissing),
      buildNativePlaybackSnapshot: () => ({ ready_state: video.readyState }),
      configureNativePlaybackElement: (element, options) =>
        calls.configured.push([element, options]),
      createNativeBufferManager: (element, callbacks) => {
        const manager = {
          element,
          callbacks,
          started: 0,
          start() {
            this.started += 1;
          },
        };
        calls.engines.push("buffer-manager");
        return manager;
      },
      createNativePlaybackEngine: (options) => {
        calls.engines.push(options);
        return { options };
      },
      isAppleTouchDevice: () => false,
      loadAVPlayer: async () => {
        calls.audioProbes += 1;
        return { detectAudioIssue: async () => state.audioIssue };
      },
      recordPlayerSuccess: (...args) => calls.successes.push(args),
      scheduleLowPriority: (callback, options) => {
        calls.scheduled.push(options);
        const cancel = () => {
          cancel.cancelled = true;
        };
        cancel.run = () => {
          if (!cancel.cancelled) callback();
        };
        calls.scheduleCancel = cancel;
        return cancel;
      },
      timerApi,
      waitForNativeReady: async () => calls.presentation.push("waitReady"),
      waitForNativeSeek: async ({ targetTime }) =>
        calls.presentation.push(`waitSeek:${targetTime}`),
      ...deps,
    },
  });
  const request = (overrides = {}) => ({
    activate: () => {
      throw new Error("native activation must not chain");
    },
    engineId: ENGINE_ID.NATIVE,
    selection: ENGINE_SELECTION.NATIVE,
    sessionId: state.sessionId,
    url: host.getCurrentUrl(),
    ...overrides,
  });
  const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

  return { activation, calls, flush, host, request, state, timerApi, video };
}

test("the activation validates its host contract up front", () => {
  assert.throws(
    () => createNativeEngineActivation({ host: {} }),
    /NativeEngineActivation host is missing/,
  );
  assert.ok(NATIVE_ENGINE_ACTIVATION_HOST_METHODS.includes("tryAVPlayerFallback"));
});

test("activation creates and registers an owned native engine, attaches the source and plays", async () => {
  const { activation, calls, flush, request, video } = createHarness({ state: { resumeTime: 42 } });

  assert.equal(activation.activate(request()), true);

  assert.deepEqual(calls.suppressed, [false]);
  assert.equal(calls.syncedPiP, 1);
  assert.deepEqual(calls.touchControls, [false]);
  assert.deepEqual(calls.configured, [[video, { resumeTime: 42 }]]);
  assert.deepEqual(calls.registered, [[ENGINE_ID.NATIVE, { ownsEngine: true }]]);
  assert.equal(calls.engines[0].video, video);
  assert.equal(calls.engines[0].resetSourceOnDestroy, false);
  assert.equal(typeof calls.engines[0].beforePause, "function");
  assert.equal(typeof calls.engines[0].beforeSeek, "function");
  assert.deepEqual(calls.loaded, ["https://example.test/movie.mp4"]);
  assert.deepEqual(calls.lifecycle[0], [
    "player_engine_selected",
    { engine: ENGINE_ID.NATIVE, reason: undefined, fallback: undefined, session_id: 9 },
  ]);
  assert.ok(calls.lifecycle.some(([stage]) => stage === "native_source_attached"));

  await flush();
  assert.ok(calls.presentation.includes("waitReady"));
  assert.ok(calls.presentation.includes("waitSeek:42"));
  assert.equal(video.playCalls, 1);
  assert.ok(calls.lifecycle.some(([stage]) => stage === "native_play_resolved"));
});

test("an existing native engine is reused instead of being recreated", () => {
  const existing = { id: ENGINE_ID.NATIVE, load: () => {}, play: async () => {} };
  const { activation, calls, request } = createHarness({ state: { nativeEngine: existing } });

  activation.activate(request());

  assert.deepEqual(calls.registered, []);
  assert.deepEqual(calls.engines, []);
});

test("native playing starts buffer monitoring but cannot teach provider memory before a frame", async () => {
  const { activation, calls, request, state, timerApi, video } = createHarness();

  activation.activate(request());
  video.paused = false;
  video.dispatchEvent(new Event("playing"));

  assert.ok(state.bufferManager, "buffer manager created for VOD");
  assert.equal(state.bufferManager.started, 1);
  assert.deepEqual(calls.presentation.slice(0, 2), ["hideLoading", "hideError"]);
  assert.deepEqual(timerApi.pending(), [], "playing alone starts no memory timer");

  await timerApi.fire(5000);
  assert.deepEqual(calls.successes, []);
});

test("a file that opens without a picture moves to AVPlayer at the saved position", () => {
  const { activation, calls, request, video } = createHarness({ state: { resumeTime: 42 } });

  activation.activate(request());
  video.videoWidth = 0;
  video.dispatchEvent(new Event("loadedmetadata"));

  assert.equal(calls.tryAVPlayer, 1);
  assert.equal(video.currentTime, 42);
});

test("a file with a picture, and one AVPlayer already tried, stay on native", () => {
  for (const [videoWidth, avPlayerAttempted] of [
    [1920, false],
    [0, true],
  ]) {
    const { activation, calls, request, video } = createHarness({ state: { avPlayerAttempted } });
    activation.activate(request());
    video.videoWidth = videoWidth;
    video.dispatchEvent(new Event("loadedmetadata"));
    assert.equal(calls.tryAVPlayer, 0);
  }
});

test("live content never creates a buffer manager and a paused element records no success", async () => {
  const { activation, calls, request, state, timerApi, video } = createHarness({
    state: { contentType: "live", streamType: "ts" },
  });

  activation.activate(request());
  video.dispatchEvent(new Event("playing"));

  assert.equal(state.bufferManager, null);
  assert.deepEqual(timerApi.pending(), [], "live playing alone does not teach memory");

  video.paused = true;
  await timerApi.fire(5000);
  assert.deepEqual(calls.successes, [], "a paused element records nothing");
});

test("GIndex playback probes audio, schedules the track probe and falls back on audio issues", async () => {
  const { activation, calls, request, state, timerApi, video } = createHarness({
    state: { sourceType: "gindex", streamType: "mkv", audioIssue: true },
  });

  activation.activate(request());
  video.dispatchEvent(new Event("playing"));

  assert.deepEqual(timerApi.pending(), [2000], "audio probe replaces the success timer");
  assert.deepEqual(calls.scheduled, [{ timeout: 5000 }]);

  calls.scheduleCancel.run();
  assert.equal(calls.probes, 1);

  await timerApi.fire(2000);
  assert.equal(calls.audioProbes, 1);
  assert.equal(calls.tryAVPlayer, 1);
  assert.ok(
    calls.lifecycle.some(
      ([stage, extra]) => stage === "native_audio_check_result" && extra.has_audio_issue === true,
    ),
  );
  assert.equal(state.bufferManager?.started, 1);
});

test("background work is cancellable and skips stale sessions", async () => {
  const { activation, calls, request, state, timerApi, video } = createHarness({
    state: { sourceType: "gindex", streamType: "mkv" },
  });

  activation.activate(request());
  video.dispatchEvent(new Event("playing"));
  activation.cancelBackgroundWork();

  assert.deepEqual(timerApi.pending(), []);
  assert.equal(calls.scheduleCancel.cancelled, true);

  activation.checkAudioAndFallback(state.sessionId);
  state.sessionId += 1;
  await timerApi.fire(2000);
  assert.equal(calls.audioProbes, 0, "a superseded session never loads the probe");
});

test("a movie whose connection drops resumes where it stopped", async () => {
  const { activation, calls, flush, request, timerApi, video } = createHarness();
  activation.activate(request());
  await flush();
  video.dispatchEvent(new Event("playing"));
  video.currentTime = 600;
  // Chrome's order: paused already set, the error, then the pause event.
  video.paused = true;
  video.error = { code: 2 };
  video.dispatchEvent(new Event("error"));
  video.dispatchEvent(new Event("pause"));
  assert.deepEqual(calls.errors, []);

  // The source is still refusing: reported as an unsupported format.
  video.error = { code: 4 };
  await timerApi.fire(NATIVE_RECONNECT_DELAYS_MS[0]);
  video.currentTime = 0;
  video.dispatchEvent(new Event("error"));
  assert.equal(calls.tryAVPlayer, 0);

  video.error = null;
  await timerApi.fire(NATIVE_RECONNECT_DELAYS_MS[1]);
  assert.equal(calls.loaded.length, 3);
  assert.equal(calls.presentation.filter((entry) => entry === "waitSeek:600").length, 1);
  assert.equal(video.playCalls, 2);
  assert.equal(calls.presentation.at(-1), "hideLoading");
  assert.deepEqual(calls.errors, []);
  assert.deepEqual(calls.recorded, []);
});

test("a movie the viewer had paused reconnects without playing", async () => {
  const { activation, flush, request, timerApi, video } = createHarness();
  activation.activate(request());
  await flush();
  video.dispatchEvent(new Event("playing"));
  video.currentTime = 600;
  video.paused = true;
  video.dispatchEvent(new Event("pause"));
  video.error = { code: 2 };
  video.dispatchEvent(new Event("error"));
  video.error = null;
  await timerApi.fire(NATIVE_RECONNECT_DELAYS_MS[0]);
  assert.equal(video.currentTime, 600);
  assert.equal(video.playCalls, 1);
});

test("a source that stays down ends in a network error", async () => {
  const { activation, calls, flush, request, timerApi, video } = createHarness();
  activation.activate(request());
  await flush();
  video.dispatchEvent(new Event("playing"));
  video.currentTime = 600;
  video.error = { code: 2 };
  video.dispatchEvent(new Event("error"));
  video.error = { code: 4 };
  for (const delay of NATIVE_RECONNECT_DELAYS_MS) {
    await timerApi.fire(delay);
    video.dispatchEvent(new Event("error"));
  }
  assert.deepEqual(calls.errors, [NATIVE_PLAYBACK_MESSAGES.NETWORK]);
  assert.equal(calls.tryAVPlayer, 0);
});

test("leaving the title cancels a pending reconnection", async () => {
  const { activation, calls, flush, request, timerApi, video } = createHarness();
  activation.activate(request());
  await flush();
  video.dispatchEvent(new Event("playing"));
  video.error = { code: 2 };
  video.dispatchEvent(new Event("error"));
  activation.destroy();
  await timerApi.fire(NATIVE_RECONNECT_DELAYS_MS[0]);
  assert.equal(calls.loaded.length, 1);
});

test("a missing file is not reported as an unsupported format", async () => {
  for (const [missing, message] of [
    [true, NATIVE_PLAYBACK_MESSAGES.UNAVAILABLE],
    [false, NATIVE_PLAYBACK_MESSAGES.UNSUPPORTED],
  ]) {
    const harness = createHarness({ state: { avPlayerAttempted: true, mediaMissing: missing } });
    harness.activation.activate(harness.request());
    harness.video.error = { code: 4 };
    harness.video.dispatchEvent(new Event("error"));
    await new Promise(setImmediate);
    assert.deepEqual(harness.calls.errors, [message]);
  }

  // The viewer moved on while the file was being checked.
  const stale = createHarness({ state: { avPlayerAttempted: true, mediaMissing: true } });
  stale.activation.activate(stale.request());
  stale.video.error = { code: 4 };
  stale.video.dispatchEvent(new Event("error"));
  stale.state.sessionId += 1;
  await new Promise(setImmediate);
  assert.deepEqual(stale.calls.errors, []);
});

test("media errors map to messages and unsupported VOD formats try AVPlayer first", async () => {
  const unsupported = createHarness();
  unsupported.activation.activate(unsupported.request());
  unsupported.video.error = { code: 4 };
  unsupported.video.dispatchEvent(new Event("error"));
  assert.equal(unsupported.calls.tryAVPlayer, 1);
  assert.deepEqual(unsupported.calls.errors, []);
  assert.deepEqual(unsupported.calls.recorded, ["error"]);

  const attempted = createHarness({ state: { avPlayerAttempted: true } });
  attempted.activation.activate(attempted.request());
  attempted.video.error = { code: 3 };
  attempted.video.dispatchEvent(new Event("error"));
  await new Promise(setImmediate);
  assert.deepEqual(attempted.calls.errors, [NATIVE_PLAYBACK_MESSAGES.UNSUPPORTED]);

  const network = createHarness();
  network.activation.activate(network.request());
  network.video.error = { code: 2 };
  network.video.dispatchEvent(new Event("error"));
  assert.deepEqual(network.calls.errors, [NATIVE_PLAYBACK_MESSAGES.NETWORK]);
  network.video.dispatchEvent(new Event("error"));
  assert.equal(network.calls.errors.length, 1, "the handler detaches after a terminal error");

  // Before any frame, an unexplained or aborted failure of a progressive VOD
  // gets the AVPlayer attempt too, instead of an error screen.
  for (const error of [null, { code: 1 }, { code: 99 }]) {
    const early = createHarness();
    early.activation.activate(early.request());
    early.video.error = error;
    early.video.dispatchEvent(new Event("error"));
    assert.equal(early.calls.tryAVPlayer, 1, `no AVPlayer attempt for ${JSON.stringify(error)}`);
    assert.deepEqual(early.calls.errors, []);
  }

  // After a frame, only codec failures move to AVPlayer.
  const late = createHarness();
  late.activation.activate(late.request());
  late.video.dispatchEvent(new Event("playing"));
  late.video.error = null;
  late.video.dispatchEvent(new Event("error"));
  assert.equal(late.calls.tryAVPlayer, 0);
  assert.deepEqual(late.calls.errors, [NATIVE_PLAYBACK_MESSAGES.FAILED]);
});

test("native errors are ignored while AVPlayer owns playback or the session moved on", () => {
  const avplayer = createHarness({ state: { usingAVPlayer: true } });
  avplayer.activation.activate(avplayer.request());
  avplayer.video.error = { code: 2 };
  avplayer.video.dispatchEvent(new Event("error"));
  assert.deepEqual(avplayer.calls.errors, []);

  const stale = createHarness();
  stale.activation.activate(stale.request());
  stale.state.sessionId += 1;
  stale.video.error = { code: 2 };
  stale.video.dispatchEvent(new Event("error"));
  assert.deepEqual(stale.calls.errors, []);
  assert.deepEqual(stale.calls.recorded, []);
});

test("detachErrorHandler removes the native listener for AVPlayer fallbacks", () => {
  const { activation, calls, request, video } = createHarness();

  activation.activate(request());
  assert.equal(activation.detachErrorHandler(), true);
  assert.equal(activation.detachErrorHandler(), false);

  video.error = { code: 2 };
  video.dispatchEvent(new Event("error"));
  assert.deepEqual(calls.errors, []);
});

test("metadata hides loading and loads torrent subtitles once", () => {
  const { activation, calls, request, video } = createHarness({ state: { sourceType: "torrent" } });

  activation.activate(request());
  video.dispatchEvent(new Event("loadedmetadata"));
  video.dispatchEvent(new Event("loadedmetadata"));

  assert.deepEqual(calls.externalSubtitles, [9]);
  assert.equal(calls.presentation.filter((entry) => entry === "hideLoading").length, 1);
});

test("playAfterResume applies autoplay and unsupported-format policies", async () => {
  const blocked = createHarness();
  blocked.video.playError = Object.assign(new Error("gesture"), { name: "NotAllowedError" });
  await blocked.activation.playAfterResume(9);
  assert.deepEqual(blocked.calls.presentation, [
    "hideLoading",
    "showAutoplayBlocked",
    "keepControlsVisible",
  ]);
  assert.deepEqual(blocked.calls.errors, []);

  const unsupported = createHarness();
  unsupported.video.playError = Object.assign(new Error("codec"), { name: "NotSupportedError" });
  await unsupported.activation.playAfterResume(9);
  assert.deepEqual(unsupported.calls.errors, [], "AVPlayer fallback path stays silent");

  const failed = createHarness({ state: { contentType: "live" } });
  failed.video.playError = Object.assign(new Error("boom"), { name: "NotSupportedError" });
  await failed.activation.playAfterResume(9);
  assert.deepEqual(failed.calls.errors, ["Falha ao iniciar reproducao: boom"]);

  const aborted = createHarness();
  aborted.video.playError = Object.assign(new Error("abort"), { name: "AbortError" });
  await aborted.activation.playAfterResume(9);
  assert.deepEqual(aborted.calls.errors, []);
  assert.deepEqual(aborted.calls.presentation, []);

  const stale = createHarness();
  await stale.activation.playAfterResume(1);
  assert.equal(stale.video.playCalls, 0);
});

test("a VOD play() rejection before any frame tries AVPlayer instead of an error screen", async () => {
  const rejected = createHarness();
  rejected.video.playError = Object.assign(new Error("decoder lost"), {
    name: "InvalidStateError",
  });
  await rejected.activation.playAfterResume(9);
  assert.equal(rejected.calls.tryAVPlayer, 1);
  assert.deepEqual(rejected.calls.errors, []);

  // Live has no AVPlayer path: the error screen stays.
  const live = createHarness({ state: { contentType: "live" } });
  live.video.playError = Object.assign(new Error("decoder lost"), { name: "InvalidStateError" });
  await live.activation.playAfterResume(9);
  assert.equal(live.calls.tryAVPlayer, 0);
  assert.deepEqual(live.calls.errors, ["Falha ao iniciar reproducao: decoder lost"]);
});

test("playAfterResume triggers showResumeToast when resumeTime exceeds 10s (AGY-10)", async () => {
  const harness = createHarness({ state: { resumeTime: 25 } });
  await harness.activation.playAfterResume(9, 25);
  assert.ok(
    harness.calls.presentation.some(
      (entry) => Array.isArray(entry) && entry[0] === "showResumeToast" && entry[1] === 25,
    ),
  );
});

test("playAfterResume prefers the registered native engine and defaults the resume time", async () => {
  const plays = [];
  const { activation, host, state } = createHarness({ state: { resumeTime: 7 } });
  state.nativeEngine = { id: ENGINE_ID.NATIVE, play: async () => plays.push("engine") };

  await activation.playAfterResume(host.getSessionId());

  assert.deepEqual(plays, ["engine"]);
});

test("native inline playback keeps gesture controls available on Apple touch devices", () => {
  const h = createHarness({ deps: { isAppleTouchDevice: () => true } });
  h.activation.activate(h.request());
  assert.deepEqual(h.calls.touchControls, [false]);
  h.activation.destroy();
});

test("resume metadata and seek share one 2500ms deadline", async () => {
  let now = 0;
  const waits = [];
  const { activation, video } = createHarness({
    deps: {
      now: () => now,
      waitForNativeReady: async ({ timeoutMs }) => {
        waits.push(timeoutMs);
        now += 2400;
      },
      waitForNativeSeek: async ({ timeoutMs, targetTime }) => {
        waits.push(timeoutMs);
        video.currentTime = targetTime;
      },
    },
  });
  await activation.playAfterResume(9, 80);
  assert.deepEqual(waits, [2500, 100]);
  assert.equal(video.currentTime, 80);
  assert.equal(video.playCalls, 1);
});

test("cancelling native background work aborts a running real audio probe", async () => {
  const probeClock = clock();
  let started;
  const running = new Promise((resolve) => {
    started = resolve;
  });
  const h = createHarness({
    deps: {
      loadAVPlayer: async () => ({
        detectAudioIssue: (video, options) => {
          // Exercise the decoded-byte path while waiting for playing.
          video.webkitAudioDecodedByteCount = 0;
          const result = detectAudioIssue(video, { ...options, timerApi: probeClock });
          started();
          return result;
        },
      }),
    },
  });
  h.activation.checkAudioAndFallback(h.state.sessionId);
  const work = h.timerApi.fire(2000);
  await running;
  assert.equal(getEventListeners(h.video, "playing").length, 1);
  h.activation.cancelBackgroundWork();
  await work;
  assert.equal(getEventListeners(h.video, "playing").length, 0);
  assert.equal(h.calls.tryAVPlayer, 0);
  assert.equal(h.activation.audioCheckAbort, null);
  probeClock.advance(10000);
  assert.equal(h.calls.tryAVPlayer, 0);
});

test("cancel during lazy audio import cannot start a probe even in the same session", async () => {
  let resolveImport;
  let probes = 0;
  const h = createHarness({
    deps: {
      loadAVPlayer: () =>
        new Promise((resolve) => {
          resolveImport = resolve;
        }),
    },
  });
  h.activation.checkAudioAndFallback(h.state.sessionId);
  const work = h.timerApi.fire(2000);
  h.activation.cancelAudioCheck();
  resolveImport({
    detectAudioIssue: () => {
      probes++;
      return true;
    },
  });
  await work;
  assert.equal(probes, 0);
  assert.equal(h.calls.tryAVPlayer, 0);
});

test("repeated native activations retain one playing/metadata listener and destroy removes all", () => {
  const h = createHarness();
  for (let i = 0; i < 3; i++) {
    h.state.sessionId++;
    h.activation.activate(h.request());
    assert.equal(getEventListeners(h.video, "playing").length, 1);
    assert.equal(getEventListeners(h.video, "loadedmetadata").length, 1);
  }
  h.video.dispatchEvent(new Event("playing"));
  assert.equal(getEventListeners(h.video, "playing").length, 0);
  h.activation.destroy();
  assert.equal(getEventListeners(h.video, "loadedmetadata").length, 0);
  assert.equal(getEventListeners(h.video, "error").length, 0);
  h.activation.destroy();
});

test("cancellation removes listeners from their original element even if host video changed", () => {
  const h = createHarness();
  const original = h.video;
  h.activation.activate(h.request());
  h.host.getVideo = () => new FakeVideo();
  h.activation.cancelBackgroundWork();
  for (const event of ["playing", "loadedmetadata", "error"]) {
    assert.equal(getEventListeners(original, event).length, 0, event);
  }
});
