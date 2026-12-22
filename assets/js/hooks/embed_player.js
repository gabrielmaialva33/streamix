import { createEmbedMessageTranslator } from "../player/embed_message_adapter.js";

const PROGRESS_INTERVAL_SECONDS = 10;

const EmbedPlayer = {
  mounted() {
    this.frame = this.el.querySelector("#embed-player-frame");
    this.embedOrigin = this.el.dataset.embedOrigin;
    this.lastProgressTime = null;
    this._destroyed = false;
    this.translator = createEmbedMessageTranslator({
      contentType: this.el.dataset.contentType,
      externalId: this.el.dataset.externalId,
      season: this.el.dataset.season,
      episode: this.el.dataset.episode,
    });

    this.onMessage = (event) => {
      if (this._destroyed || event.origin !== this.embedOrigin) return;
      if (!this.frame || event.source !== this.frame.contentWindow) return;

      for (const action of this.translator.translate(event)) {
        if (action.type === "progress") this.reportProgress(action);
        if (action.type === "error") this.showEmbedError(action.reason);
      }
    };

    this.onLoad = () => this.resumeBingePlayback();
    window.addEventListener("message", this.onMessage);
    this.frame?.addEventListener("load", this.onLoad);
  },

  reportProgress({ currentTime, duration }) {
    const previousTime = this.lastProgressTime;
    if (previousTime === currentTime) return;
    const seekedBack = previousTime !== null && currentTime < previousTime;
    const intervalReached =
      previousTime === null || currentTime - previousTime >= PROGRESS_INTERVAL_SECONDS;
    const completed = currentTime >= duration;

    if (!seekedBack && !intervalReached && !completed) return;
    this.lastProgressTime = currentTime;
    this.pushEventSafe("progress_update", {
      current_time: currentTime,
      duration,
      percent: Math.min(100, Math.round((currentTime / duration) * 100)),
    });
  },

  resumeBingePlayback() {
    if (this.embedOrigin !== "https://bingeapi.st" || !this.frame?.contentWindow) return;
    const startAt = Number(this.el.dataset.startAt);
    if (!Number.isFinite(startAt) || startAt <= 0) return;

    this.frame.contentWindow.postMessage(
      {
        source: "bingeapi_player_command",
        command: "seek",
        value: startAt,
      },
      this.embedOrigin,
    );
  },

  showEmbedError(reason) {
    this.pushEventSafe("player_error", { stage: "embed", reason });
    const container = this.el.querySelector("#embed-error-container");
    const message = this.el.querySelector("[data-embed-error-message]");
    const hint = this.el.querySelector("[data-embed-error-hint]");
    if (message) message.textContent = reason;
    if (hint) hint.textContent = "Volte aos detalhes e escolha outra fonte manualmente.";
    container?.classList.remove("hidden");
    container?.classList.add("flex");
  },

  pushEventSafe(event, payload) {
    if (this._destroyed || !this.el.isConnected) return;
    this.pushEvent(event, payload);
  },

  destroyed() {
    this._destroyed = true;
    window.removeEventListener("message", this.onMessage);
    this.frame?.removeEventListener("load", this.onLoad);
    this.frame = null;
    this.translator = null;
  },
};

export default EmbedPlayer;
