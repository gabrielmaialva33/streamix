import { playerLogger as log } from "../core/logger.js";
import { NativeBufferManager } from "../media/native_buffer.js";
import { ENGINE_ID, ENGINE_SELECTION } from "./engine_contract.js";
import {
  configureNativePlaybackElement,
  waitForNativeReady,
  waitForNativeSeek,
} from "./native_playback_controller.js";
import { createNativePlaybackEngine } from "./native_playback_engine.js";
import { buildNativePlaybackSnapshot } from "./native_playback_snapshot.js";
import {
  assertActivationHost,
  PLAYBACK_ENGINE_ACTIVATION_HOST_METHODS,
} from "./playback_engine_activation.js";
import { scheduleLowPriority } from "./playback_environment.js";
import { loadAVPlayer } from "./playback_module_loader.js";
import { mediaErrorCode } from "./playback_reasons.js";

export const NATIVE_PLAYBACK_MESSAGES = Object.freeze({
  ABORTED: "Reproducao cancelada",
  FAILED: "Falha na reproducao",
  NETWORK: "Erro de rede - verifique sua conexao",
  UNAVAILABLE: "Arquivo indisponível na fonte",
  UNSUPPORTED: "Formato nao suportado pelo navegador",
});

export const NATIVE_AUDIO_CHECK_DELAY_MS = 2_000;
export const NATIVE_METADATA_PROBE_TIMEOUT_MS = 5_000;

// HTMLMediaElement error codes. Spelled out so the activation stays usable
// without the browser global.
const MEDIA_ERR_NETWORK = 2;
const MEDIA_PROBE_TIMEOUT_MS = 5_000;

// Waits before each reconnection of a movie whose connection dropped.
export const NATIVE_RECONNECT_DELAYS_MS = Object.freeze([1_000, 3_000, 6_000]);
const RECONNECT_READY_TIMEOUT_MS = 15_000;
// Playback past the drop that earns the full set of reconnections again.
const RECONNECT_STABLE_SECONDS = 30;

export const NATIVE_ENGINE_ACTIVATION_HOST_METHODS = Object.freeze([
  ...PLAYBACK_ENGINE_ACTIVATION_HOST_METHODS,
  "getContentType",
  "getNativeBufferManager",
  "getNativeBufferingController",
  "getNativePlaybackEngine",
  "getPresentation",
  "getSourceType",
  "getStreamType",
  "getVideo",
  "isAVPlayerAttempted",
  "isDestroyed",
  "isSwitchingToAVPlayer",
  "isUsingAVPlayer",
  "lifecycleLogsEnabled",
  "loadNativeExternalSubtitle",
  "probeMetadataInBackground",
  "recordPlaybackError",
  "registerMediaElementEngine",
  "reportLifecycle",
  "setNativeBufferManager",
  "setNativePlaybackEventsSuppressed",
  "setNativeTouchControls",
  "showPlaybackError",
  "syncPiPAvailability",
  "takeResumeTime",
  "tryAVPlayerFallback",
]);

const defaultDependencies = {
  buildNativePlaybackSnapshot,
  configureNativePlaybackElement,
  createNativeBufferManager: (video, callbacks) => new NativeBufferManager(video, callbacks),
  createNativePlaybackEngine,
  loadAVPlayer,
  scheduleLowPriority,
  timerApi: globalThis,
  now: () => performance.now(),
  isMediaMissing,
  waitForNativeReady,
  waitForNativeSeek,
};

// `<video>` reports a source that answers 404 with the same code as a codec it
// cannot decode. Only the response tells them apart.
async function isMediaMissing(url) {
  try {
    const response = await fetch(url, {
      headers: { Range: "bytes=0-0" },
      signal: AbortSignal.timeout(MEDIA_PROBE_TIMEOUT_MS),
    });
    await response.body?.cancel();
    return response.status === 404 || response.status === 410;
  } catch {
    return false;
  }
}

/**
 * Activates playback on the bare `<video>` element.
 *
 * Owns the concrete NativePlaybackEngine, the native buffer monitor, the
 * post-start audio probe, the deferred GIndex track probe and the codec-memory
 * confirmation timer. Cross-engine policy (AVPlayer fallback, presentation)
 * is reached only through the explicit host surface.
 */
export class NativeEngineActivation {
  constructor({ dependencies = {}, host, logger = log } = {}) {
    this.host = assertActivationHost(
      host,
      NATIVE_ENGINE_ACTIVATION_HOST_METHODS,
      "NativeEngineActivation",
    );
    this.deps = { ...defaultDependencies, ...dependencies };
    this.logger = logger;

    this.audioCheckTimer = null;
    this.audioCheckAbort = null;
    this.errorHandler = null;
    this.errorVideo = null;
    this.activationListeners = new Set();
    this.metadataProbeCancel = null;
    this.reconnectTimer = null;
    this.reconnect = null;
  }

  get id() {
    return ENGINE_ID.NATIVE;
  }

  get selection() {
    return ENGINE_SELECTION.NATIVE;
  }

  createEngine() {
    return this.deps.createNativePlaybackEngine({
      video: this.host.getVideo(),
      beforePause: () => this.host.getNativeBufferManager()?.markIntentionalPause(),
      beforeSeek: () => this.host.getNativeBufferingController()?.prepareSeek(),
      resetSourceOnDestroy: false,
    });
  }

  activate(request) {
    const { sessionId, url } = request;
    if (!this.host.isSessionCurrent(sessionId)) return false;
    this.cancelBackgroundWork();
    const video = this.host.getVideo();

    this.host.setNativePlaybackEventsSuppressed(false);
    this.host.syncPiPAvailability();
    // Whether this activation ever showed a frame: before that, any failure of
    // a progressive VOD earns one AVPlayer attempt.
    this.framePresented = false;
    this.reconnect = null;
    const resumeTime = this.host.takeResumeTime();
    this.logger.info("Playing with native video element, url:", url);
    // Inline playback uses the same gesture chrome on every device. Safari's
    // native fullscreen remains owned by PlaybackBrowserIntegration.
    this.host.setNativeTouchControls(false);
    this.deps.configureNativePlaybackElement(video, { resumeTime });

    const nativeEngine =
      this.host.getNativePlaybackEngine() ??
      this.host.registerMediaElementEngine(ENGINE_ID.NATIVE, this.createEngine(), {
        ownsEngine: true,
      });
    this.host.reportLifecycle("player_engine_selected", {
      engine: ENGINE_ID.NATIVE,
      reason: request.reason,
      fallback: request.fallback,
      session_id: sessionId,
    });
    nativeEngine.load(url);
    this.trace("native_source_attached", sessionId);

    const playHandler = () => {
      if (!this.host.isSessionCurrent(sessionId)) return;

      this.framePresented = true;
      this.logger.debug("Native playback started");
      this.trace("native_playing", sessionId);
      const presentation = this.host.getPresentation();
      presentation?.hideLoading();
      presentation?.hideError();

      this.ensureBufferManager(video);

      if (this.shouldCheckAudio()) {
        this.checkAudioAndFallback(sessionId);
      }

      if (this.host.getSourceType() === "gindex") {
        this.scheduleMetadataProbe();
      }
    };

    const errorHandler = async () => {
      if (!this.host.isSessionCurrent(sessionId)) return;

      if (this.host.isUsingAVPlayer() || this.host.isSwitchingToAVPlayer()) {
        this.logger.debug(
          "[VideoPlayer] Ignoring stale native video error during AVPlayer playback",
        );
        return;
      }

      if (this.tryReconnect(request)) return;

      const reason =
        this.reconnect?.pending || video.error?.code === MEDIA_ERR_NETWORK
          ? "network_error"
          : "fatal_media_error";
      let message = this.resolveMediaError(video.error);
      if (message == null) return;
      video.removeEventListener("error", errorHandler);

      if (message === NATIVE_PLAYBACK_MESSAGES.UNSUPPORTED) {
        const missing = await this.deps.isMediaMissing(url);
        if (!this.host.isSessionCurrent(sessionId)) return;
        if (missing) message = NATIVE_PLAYBACK_MESSAGES.UNAVAILABLE;
      }

      this.host.showPlaybackError(message, null, reason);
    };

    this.detachErrorHandler();
    this.errorHandler = errorHandler;
    this.errorVideo = video;

    // Chrome pauses the element before it reports a fatal error, so `paused`
    // cannot tell a viewer's pause from a dropped connection.
    this.wantsPlayback = true;
    this.listen(video, "play", () => {
      this.wantsPlayback = true;
    });
    this.listen(video, "pause", () => {
      if (!video.error) this.wantsPlayback = false;
    });

    this.listenOnce(video, "playing", playHandler);
    video.addEventListener("error", errorHandler);
    this.listenOnce(video, "loadedmetadata", () => {
      if (!this.host.isSessionCurrent(sessionId)) return;
      this.trace("native_metadata_loaded", sessionId);
      if (this.fallBackWithoutPicture(video, resumeTime)) return;
      this.host.getPresentation()?.hideLoading();
      if (this.host.getSourceType() === "torrent") this.host.loadNativeExternalSubtitle(sessionId);
    });

    this.playAfterResume(sessionId, resumeTime).catch((error) => {
      if (error?.name === "AbortError") return;
      this.logger.debug("Native playback start failed:", error);
    });

    return true;
  }

  async playAfterResume(sessionId, resumeTime = this.host.takeResumeTime()) {
    const video = this.host.getVideo();
    if (!video || !this.host.isSessionCurrent(sessionId)) return;

    const isCurrent = () => this.host.isSessionCurrent(sessionId);

    if (resumeTime > 0) {
      this.logger.debug("Resuming from saved position before play:", resumeTime);
      this.trace("native_resume_prepare", sessionId, { resume_time: resumeTime });
      const deadline = this.deps.now() + 2_500;
      await this.deps.waitForNativeReady({ video, isCurrent, timeoutMs: 2_500 });
      if (!isCurrent()) return;
      this.trace("native_resume_ready", sessionId, { resume_time: resumeTime });
      await this.deps.waitForNativeSeek({
        video,
        targetTime: resumeTime,
        timeoutMs: Math.max(0, deadline - this.deps.now()),
        isCurrent,
        onSeekError: (error) =>
          this.logger.debug("[VideoPlayer] Native seek before play failed:", error.message),
      });
      if (!isCurrent()) return;
      this.trace("native_resume_seeked", sessionId, { resume_time: resumeTime });
    }

    if (!isCurrent()) return;

    try {
      this.trace("native_play_request", sessionId, { resume_time: resumeTime });
      const nativeEngine = this.host.getNativePlaybackEngine();
      await (nativeEngine ? nativeEngine.play() : video.play());
      if (!isCurrent()) return;
      this.trace("native_play_resolved", sessionId, { resume_time: resumeTime });
      if (resumeTime > 10) {
        this.host.getPresentation()?.showResumeToast?.(resumeTime, () => this.host.seekTo(0));
      }
    } catch (error) {
      if (!isCurrent()) return;
      if (error?.name === "AbortError") return;
      this.trace("native_play_rejected", sessionId, {
        resume_time: resumeTime,
        error_name: error?.name,
        error_message: error?.message,
      });
      this.logger.debug("Native play prevented:", error);
      const presentation = this.host.getPresentation();
      presentation?.hideLoading();

      if (error?.name === "NotSupportedError" && this.canTryAVPlayerForCurrentVod()) {
        this.logger.debug("[VideoPlayer] Native play failed, AVPlayer fallback will be attempted");
        return;
      }

      // Any other rejection before a frame (not a blocked autoplay) used to
      // end the session on an error screen; AVPlayer may still play it.
      if (
        error?.name !== "NotAllowedError" &&
        !this.framePresented &&
        this.canTryAVPlayerForCurrentVod()
      ) {
        this.host.recordPlaybackError("play_rejected");
        this.host.tryAVPlayerFallback("failover");
        return;
      }

      if (error?.name === "NotAllowedError") {
        presentation?.showAutoplayBlocked?.();
        presentation?.keepControlsVisible();
      } else {
        this.host.showPlaybackError(`Falha ao iniciar reproducao: ${error?.message}`);
      }
    }
  }

  // Chrome plays a file whose video codec it lacks (HEVC, MPEG-4 Part 2) as
  // sound over a black picture and reports no error. A zero width once the
  // metadata is in is the only sign of it.
  fallBackWithoutPicture(video, resumeTime) {
    if (video.videoWidth !== 0 || !this.canTryAVPlayerForCurrentVod()) return false;

    // The saved position was already taken and its seek has not run yet:
    // leave it on the element, where the fallback reads it.
    if (resumeTime > 0) video.currentTime = resumeTime;
    this.host.recordPlaybackError("media_unsupported");
    this.host.tryAVPlayerFallback("fallback_codec");
    return true;
  }

  canTryAVPlayerForCurrentVod() {
    if (this.host.getContentType() !== "vod" || this.host.isAVPlayerAttempted()) return false;

    const streamType = this.host.getStreamType();
    return (
      streamType === "mp4" ||
      streamType === "mkv" ||
      this.host.getSourceType() === "gindex" ||
      streamType === "unknown"
    );
  }

  shouldCheckAudio() {
    if (this.host.getContentType() !== "vod") return false;

    const sourceType = this.host.getSourceType();
    const streamType = this.host.getStreamType();

    // Xtream VOD ships H.264 + AAC by default through XUI, both of
    // which `<video>` decodes natively across every supported browser.
    // The audio-issue probe is meant to catch GIndex / unknown rips
    // that carry AC3/EAC3/DTS — running it on Xtream MP4 only adds
    // false positives (e.g. brief silent first frames) that then
    // wrongly demote the player to AVPlayer's libmedia WASM path,
    // which is the 30-55 s startup we are trying to avoid.
    if (sourceType === "xtream" && streamType === "mp4") return false;

    return (
      sourceType === "gindex" ||
      streamType === "mp4" ||
      streamType === "mkv" ||
      streamType === "unknown"
    );
  }

  checkAudioAndFallback(sessionId) {
    this.cancelAudioCheck();
    const abort = new AbortController();
    this.audioCheckAbort = abort;
    const isCurrent = () => !abort.signal.aborted && this.host.isSessionCurrent(sessionId);

    this.audioCheckTimer = this.deps.timerApi.setTimeout(async () => {
      this.audioCheckTimer = null;

      try {
        if (!isCurrent()) return;

        this.trace("native_audio_check_start", sessionId);
        const { detectAudioIssue } = await this.deps.loadAVPlayer();
        if (!isCurrent()) return;

        const hasAudioIssue = await detectAudioIssue(this.host.getVideo(), {
          signal: abort.signal,
        });
        if (!isCurrent()) return;

        this.trace("native_audio_check_result", sessionId, { has_audio_issue: hasAudioIssue });

        if (hasAudioIssue) {
          this.logger.debug("[VideoPlayer] Audio issue detected, auto-switching to AVPlayer");
          this.host.tryAVPlayerFallback("fallback_audio");
        } else {
          this.logger.debug("[VideoPlayer] Audio working correctly");
        }
      } catch (error) {
        this.logger.warn("[VideoPlayer] Could not check audio:", error);
      } finally {
        if (this.audioCheckAbort === abort) this.audioCheckAbort = null;
      }
    }, NATIVE_AUDIO_CHECK_DELAY_MS);
  }

  cancelAudioCheck() {
    const active = this.audioCheckTimer != null || this.audioCheckAbort != null;
    this.deps.timerApi.clearTimeout(this.audioCheckTimer);
    this.audioCheckTimer = null;
    this.audioCheckAbort?.abort();
    this.audioCheckAbort = null;
    return active;
  }

  listen(video, event, handler) {
    this.activationListeners.add(() => video.removeEventListener(event, handler));
    video.addEventListener(event, handler);
  }

  listenOnce(video, event, callback) {
    const dispose = () => {
      video.removeEventListener(event, handler);
      this.activationListeners.delete(dispose);
    };
    const handler = () => {
      dispose();
      callback();
    };
    this.activationListeners.add(dispose);
    video.addEventListener(event, handler);
  }

  cancelBackgroundWork() {
    for (const dispose of this.activationListeners) dispose();
    this.activationListeners.clear();
    this.detachErrorHandler();
    this.cancelAudioCheck();
    this.deps.timerApi.clearTimeout(this.reconnectTimer);
    this.reconnectTimer = null;
    this.reconnect = null;
    this.metadataProbeCancel?.();
    this.metadataProbeCancel = null;
  }

  detachErrorHandler() {
    if (!this.errorHandler) return false;
    this.errorVideo?.removeEventListener("error", this.errorHandler);
    this.errorHandler = null;
    this.errorVideo = null;
    return true;
  }

  destroy() {
    this.cancelBackgroundWork();
    this.detachErrorHandler();
  }

  ensureBufferManager(video) {
    if (this.host.getNativeBufferManager() || this.host.getContentType() !== "vod") return;

    // Native Buffer Manager for MP4/MKV streams.
    const manager = this.deps.createNativeBufferManager(video, {
      onBufferHealthChange: (status) => {
        this.logger.debug(
          `[NativeBuffer] Health: ${status.health}, buffer: ${status.bufferAhead.toFixed(1)}s`,
        );
      },
      onStall: (info) => {
        if (!info.isRealStall) {
          this.logger.debug(`[NativeBuffer] Brief buffer wait #${info.totalStalls}`);
          return;
        }

        if (!info.shouldRecover) {
          this.logger.debug(`[NativeBuffer] Stall observed #${info.totalStalls}`);
          return;
        }

        this.logger.warn(`[NativeBuffer] Stall detected #${info.totalStalls}`);
        this.host.getPresentation()?.showLoading();
      },
      onRecovery: () => {
        this.host.getPresentation()?.hideLoading();
      },
    });
    this.host.setNativeBufferManager(manager);
    manager.start();
    this.logger.info("[VideoPlayer] Native buffer monitoring enabled");
  }

  scheduleMetadataProbe() {
    // For GIndex content, probe metadata in background to detect audio and
    // subtitle tracks. Native playback starts fast while tracks are detected.
    this.metadataProbeCancel?.();
    this.metadataProbeCancel = this.deps.scheduleLowPriority(
      () => {
        this.metadataProbeCancel = null;
        if (!this.host.isDestroyed() && !this.host.isUsingAVPlayer()) {
          this.host.probeMetadataInBackground();
        }
      },
      { timeout: NATIVE_METADATA_PROBE_TIMEOUT_MS },
    );
  }

  /**
   * Picks a movie up where its connection dropped.
   *
   * `<video>` never retries on its own: one cut response ends playback, although
   * asking again a moment later works. While reconnecting, every error counts
   * as a failed attempt, because a source that answers 503 is reported with the
   * code of an unsupported format.
   */
  tryReconnect({ sessionId, url }) {
    const video = this.host.getVideo();
    const dropped = this.reconnect?.pending || video.error?.code === MEDIA_ERR_NETWORK;
    if (!dropped || !this.framePresented || this.host.getContentType() !== "vod") return false;

    if (!this.reconnect?.pending) {
      const position = video.currentTime;
      const recovered =
        !this.reconnect || position > this.reconnect.position + RECONNECT_STABLE_SECONDS;
      this.reconnect = {
        attempts: recovered ? 0 : this.reconnect.attempts,
        pending: true,
        position,
      };
    }

    const delay = NATIVE_RECONNECT_DELAYS_MS[this.reconnect.attempts];
    if (delay === undefined) return false;

    this.reconnect.attempts += 1;
    this.trace("native_reconnect", sessionId, { attempt: this.reconnect.attempts });
    this.host.getPresentation()?.showLoading();
    this.deps.timerApi.clearTimeout(this.reconnectTimer);
    this.reconnectTimer = this.deps.timerApi.setTimeout(() => {
      this.reconnectTimer = null;
      return this.reloadAtDrop(sessionId, url);
    }, delay);
    return true;
  }

  async reloadAtDrop(sessionId, url) {
    const drop = this.reconnect;
    const { attempts } = drop;
    // A later error starts another attempt, which takes over from this one.
    const isCurrent = () =>
      this.host.isSessionCurrent(sessionId) &&
      this.reconnect === drop &&
      drop.attempts === attempts;
    if (!isCurrent()) return;

    const video = this.host.getVideo();
    const nativeEngine = this.host.getNativePlaybackEngine();
    nativeEngine.load(url);
    await this.deps.waitForNativeReady({
      video,
      isCurrent,
      timeoutMs: RECONNECT_READY_TIMEOUT_MS,
    });
    if (!isCurrent() || video.error) return;

    await this.deps.waitForNativeSeek({ video, targetTime: drop.position, isCurrent });
    if (!isCurrent() || video.error) return;

    try {
      if (this.wantsPlayback) await nativeEngine.play();
    } catch (error) {
      if (!isCurrent()) return;
      if (error?.name !== "NotAllowedError") return;
      this.host.getPresentation()?.showAutoplayBlocked?.();
    }
    if (!isCurrent()) return;

    drop.pending = false;
    this.host.getPresentation()?.hideLoading();
  }

  resolveMediaError(error) {
    const code = this.reconnect?.pending ? "media_network" : mediaErrorCode(error);
    this.host.recordPlaybackError(code);

    if (code === "media_network") return NATIVE_PLAYBACK_MESSAGES.NETWORK;

    // A codec the browser cannot decode: AVPlayer decodes it in software,
    // even mid-playback.
    const unsupported = code === "media_decode" || code === "media_unsupported";

    // Before the first frame, an aborted or unexplained failure of a
    // progressive VOD also gets one AVPlayer attempt. Telemetry showed native
    // MP4 sessions ending on "fatal_media_error" without ever trying it.
    if ((unsupported || !this.framePresented) && this.canTryAVPlayerForCurrentVod()) {
      this.logger.debug("[VideoPlayer] Native playback failed, trying AVPlayer fallback", code);
      this.host.tryAVPlayerFallback(unsupported ? "fallback_codec" : "failover");
      return null;
    }

    if (!error) return NATIVE_PLAYBACK_MESSAGES.FAILED;

    switch (code) {
      case "media_aborted":
        return NATIVE_PLAYBACK_MESSAGES.ABORTED;
      case "media_decode":
      case "media_unsupported":
        return NATIVE_PLAYBACK_MESSAGES.UNSUPPORTED;
      default:
        return NATIVE_PLAYBACK_MESSAGES.FAILED;
    }
  }

  trace(stage, sessionId, extra = {}) {
    if (!this.host.lifecycleLogsEnabled()) return;

    const payload = {
      session_id: sessionId,
      ...this.deps.buildNativePlaybackSnapshot(this.host.getVideo()),
      ...extra,
    };

    this.logger.debug(`[VideoPlayer] ${stage}`, payload);
    this.host.reportLifecycle(stage, payload);
  }
}

export function createNativeEngineActivation(options) {
  return new NativeEngineActivation(options);
}
