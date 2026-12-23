import assert from "node:assert/strict";
import test from "node:test";
import { readSource as readFile } from "./support/player_hook_source.js";

const hookUrl = new URL("../hooks/video_player.js", import.meta.url);
const avPlayerActivationUrl = new URL("../player/avplayer_engine_activation.js", import.meta.url);

async function hookSource() {
  return readFile(hookUrl, "utf8");
}

async function avPlayerActivationSource() {
  return readFile(avPlayerActivationUrl, "utf8");
}

test("advanced engines are visible to the orchestrator without transferring ownership", async () => {
  const source = await hookSource();

  assert.match(source, /trackManagedEngine\(engineId, engine\) \{[\s\S]*registryOwnsEngine: false/);

  assert.match(
    await avPlayerActivationSource(),
    /this\.host\.trackManagedEngine\(ENGINE_ID\.AVPLAYER, engine\);/,
  );
  assert.match(
    source,
    /trackManagedEngine: \(engineId, engine\) => this\.trackManagedEngine\(engineId, engine\)/,
  );
});

test("the hook still owns advanced-engine teardown", async () => {
  const source = await hookSource();

  assert.match(source, /teardownAVPlayer\(/);
  assert.doesNotMatch(source, /trackManagedEngine\([^)]*\)[\s\S]{0,120}registryOwnsEngine: true/);
});
