import assert from "node:assert/strict";
import test from "node:test";
import VideoPlayer from "../hooks/video_player.js";
import { PlaybackSession } from "../player/playback_session.js";
import { playerComposition } from "../player/player_composition.js";
import { playerSessionLifecycle } from "../player/player_session_lifecycle.js";

function hook() {
  return Object.assign({}, VideoPlayer, {
    el: { dataset: {}, querySelector: () => null },
    playbackSessionId: 0,
    playbackMetrics: new PlaybackSession(),
    avPlayerTeardownQueue: { drain: async () => {}, destroy: async () => {} },
    pushEvent() {},
  });
}

function deferred() {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

test("the imported hook actually installs composition and lifecycle", () => {
  assert.equal(VideoPlayer.initializeState, playerComposition.initializeState);
  assert.equal(
    VideoPlayer.initPlaybackEngineTransitionController,
    playerComposition.initPlaybackEngineTransitionController,
  );
  assert.equal(VideoPlayer.cleanup, playerSessionLifecycle.cleanup);
  assert.equal(VideoPlayer.destroyed, playerSessionLifecycle.destroyed);
});

test("real cleanup invalidates the session before cancelling and never activates late work", async (t) => {
  const player = hook();
  const loading = deferred();
  const entered = deferred();
  const events = [];
  player.avPlayerTeardownQueue.destroy = async () => events.push("destroy");
  player.initPlaybackEngineTransitionController();
  const controller = player.playbackEngineTransitionController;
  t.after(() => controller.destroy());
  const operation = controller.transition({
    createEngine: () => ({}),
    loadEngine: () => {
      entered.resolve();
      return loading.promise;
    },
    activateEngine: () => events.push("activate"),
  });
  await entered.promise;
  const session = player.playbackSessionId;
  const cancel = controller.cancel.bind(controller);
  t.mock.method(controller, "cancel", (reason) => {
    assert.equal(reason, "cleanup");
    assert.equal(player.isCurrentPlaybackSession(session), false);
    return cancel(reason);
  });
  player.cleanup();
  loading.resolve();
  await operation;
  assert.deepEqual(events, ["destroy"]);
});

test("destroyed terminates the controller before cleanup cancels the session", (t) => {
  const player = hook();
  player.initPlaybackEngineTransitionController();
  const controller = player.playbackEngineTransitionController;
  const calls = [];
  const destroy = controller.destroy.bind(controller);
  const cancel = controller.cancel.bind(controller);
  t.mock.method(controller, "destroy", () => {
    calls.push("destroy");
    return destroy();
  });
  t.mock.method(controller, "cancel", (reason) => {
    calls.push(reason);
    return cancel(reason);
  });
  player.destroyed();
  assert.ok(calls.indexOf("destroy") < calls.indexOf("cleanup"));
  assert.equal(player.playbackEngineTransitionController, null);
  assert.equal(player._destroyed, true);
});
