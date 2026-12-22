import assert from "node:assert/strict";
import test from "node:test";

import EmbedPlayer from "../hooks/embed_player.js";
import { createEmbedMessageTranslator } from "../player/embed_message_adapter.js";

const movieIdentity = { contentType: "movie", externalId: "550" };

test("BingeAPI pairs time with duration before emitting progress", () => {
  const translator = createEmbedMessageTranslator(movieIdentity);
  const timeMessage = {
    origin: "https://bingeapi.st",
    data: { source: "bingeapi_player", event: "time", info: 12.5 },
  };

  assert.deepEqual(translator.translate(timeMessage), []);
  assert.deepEqual(
    translator.translate({
      origin: "https://bingeapi.st",
      data: { source: "bingeapi_player", event: "duration", info: 120 },
    }),
    [],
  );
  assert.deepEqual(translator.translate(timeMessage), [
    { type: "progress", currentTime: 12.5, duration: 120 },
  ]);
  assert.deepEqual(
    translator.translate({ ...timeMessage, origin: "https://attacker.example" }),
    [],
  );
});

test("BingeAPI reports a fatal player error without selecting another source", () => {
  const translator = createEmbedMessageTranslator(movieIdentity);

  assert.deepEqual(
    translator.translate({
      origin: "https://bingeapi.st",
      data: { source: "bingeapi_player", event: "error", info: "all servers failed" },
    }),
    [{ type: "error", reason: "BingeAPI não conseguiu reproduzir esta fonte." }],
  );
});

test("Viduki reads only the current movie from MEDIA_DATA", () => {
  const translator = createEmbedMessageTranslator(movieIdentity);
  const message = {
    origin: "https://www.viduki.net",
    data: {
      type: "MEDIA_DATA",
      data: {
        1399: { id: "1399", type: "tv", progress: { watched: 80, duration: 900 } },
        550: { id: "550", type: "movie", progress: { watched: 42.5, duration: 600 } },
      },
    },
  };

  assert.deepEqual(translator.translate(message), [
    { type: "progress", currentTime: 42.5, duration: 600 },
  ]);
  assert.deepEqual(translator.translate({ ...message, origin: "https://viduki.net" }), []);
});

test("Viduki selects the requested season and episode, not aggregate show progress", () => {
  const translator = createEmbedMessageTranslator({
    contentType: "episode",
    externalId: "1399",
    season: "2",
    episode: "3",
  });

  assert.deepEqual(
    translator.translate({
      origin: "https://www.viduki.net",
      data: {
        type: "MEDIA_DATA",
        data: {
          1399: {
            id: "1399",
            type: "tv",
            progress: { watched: 999, duration: 3000 },
            show_progress: {
              s2e3: { progress: { watched: 75, duration: 3300 } },
              s2e4: { progress: { watched: 100, duration: 3300 } },
            },
          },
        },
      },
    }),
    [{ type: "progress", currentTime: 75, duration: 3300 }],
  );
});

test("Viduki all-servers-failed is an error, never an automatic failover request", () => {
  const translator = createEmbedMessageTranslator(movieIdentity);

  assert.deepEqual(
    translator.translate({
      origin: "https://www.viduki.net",
      data: { type: "viduki:all-servers-failed", stage: "playback-error" },
    }),
    [{ type: "error", reason: "Viduki esgotou os servidores desta fonte." }],
  );
});

function hookFixture(t) {
  const previousWindow = globalThis.window;
  const windowListeners = new Map();
  const frameListeners = new Map();
  const sentCommands = [];
  const contentWindow = {
    postMessage: (command, origin) => sentCommands.push({ command, origin }),
  };
  const frame = {
    contentWindow,
    addEventListener: (event, callback) => frameListeners.set(event, callback),
    removeEventListener: (event) => frameListeners.delete(event),
  };
  const classes = new Set(["hidden"]);
  const container = {
    classList: {
      add: (name) => classes.add(name),
      remove: (name) => classes.delete(name),
    },
  };
  const message = { textContent: "" };
  const hint = { textContent: "" };
  const elements = new Map([
    ["#embed-player-frame", frame],
    ["#embed-error-container", container],
    ["[data-embed-error-message]", message],
    ["[data-embed-error-hint]", hint],
  ]);
  const pushedEvents = [];
  const context = {
    ...EmbedPlayer,
    el: {
      isConnected: true,
      dataset: {
        contentType: "movie",
        externalId: "550",
        embedOrigin: "https://bingeapi.st",
        startAt: "31",
      },
      querySelector: (selector) => elements.get(selector) || null,
    },
    pushEvent: (event, payload) => pushedEvents.push({ event, payload }),
  };

  globalThis.window = {
    addEventListener: (event, callback) => windowListeners.set(event, callback),
    removeEventListener: (event) => windowListeners.delete(event),
  };
  t.after(() => {
    globalThis.window = previousWindow;
  });

  return {
    context,
    contentWindow,
    sentCommands,
    pushedEvents,
    classes,
    message,
    hint,
    windowListeners,
    frameListeners,
  };
}

test("hook validates the sender window, throttles progress and resumes BingeAPI manually", (t) => {
  const fixture = hookFixture(t);
  EmbedPlayer.mounted.call(fixture.context);
  fixture.frameListeners.get("load")();

  assert.deepEqual(fixture.sentCommands, [
    {
      command: { source: "bingeapi_player_command", command: "seek", value: 31 },
      origin: "https://bingeapi.st",
    },
  ]);

  const emit = fixture.windowListeners.get("message");
  emit({
    origin: "https://bingeapi.st",
    source: fixture.contentWindow,
    data: { source: "bingeapi_player", event: "duration", info: 100 },
  });
  emit({
    origin: "https://bingeapi.st",
    source: {},
    data: { source: "bingeapi_player", event: "time", info: 35 },
  });
  assert.equal(fixture.pushedEvents.length, 0);

  const timeEvent = (seconds) => ({
    origin: "https://bingeapi.st",
    source: fixture.contentWindow,
    data: { source: "bingeapi_player", event: "time", info: seconds },
  });
  emit(timeEvent(35));
  emit(timeEvent(36));
  emit(timeEvent(45));

  assert.deepEqual(
    fixture.pushedEvents.map(({ event, payload }) => [event, payload.current_time]),
    [
      ["progress_update", 35],
      ["progress_update", 45],
    ],
  );

  EmbedPlayer.destroyed.call(fixture.context);
  assert.equal(fixture.windowListeners.has("message"), false);
  assert.equal(fixture.frameListeners.has("load"), false);
});

test("hook presents provider errors without requesting source failover", (t) => {
  const fixture = hookFixture(t);
  EmbedPlayer.mounted.call(fixture.context);

  fixture.windowListeners.get("message")({
    origin: "https://bingeapi.st",
    source: fixture.contentWindow,
    data: { source: "bingeapi_player", event: "error" },
  });

  assert.deepEqual(fixture.pushedEvents, [
    {
      event: "player_error",
      payload: { stage: "embed", reason: "BingeAPI não conseguiu reproduzir esta fonte." },
    },
  ]);
  assert.equal(fixture.classes.has("hidden"), false);
  assert.equal(fixture.classes.has("flex"), true);
  assert.equal(fixture.hint.textContent, "Volte aos detalhes e escolha outra fonte manualmente.");
  EmbedPlayer.destroyed.call(fixture.context);
});
