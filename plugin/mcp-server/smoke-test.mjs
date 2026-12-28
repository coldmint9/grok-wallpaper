#!/usr/bin/env node
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import http from "node:http";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, "../..");
const temp = await fs.mkdtemp(path.join(os.tmpdir(), "agent-wallpaper-test-"));
const requests = [];
let missingRoutes = false;

const bridge = http.createServer(async (req, res) => {
  let body = "";
  for await (const chunk of req) body += chunk;
  requests.push({ method: req.method, path: req.url, body: body ? JSON.parse(body) : undefined });
  if (missingRoutes) {
    res.writeHead(404, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ ok: false, error: "not_found" }));
    return;
  }
  res.writeHead(200, { "Content-Type": "application/json" });
  res.end(JSON.stringify({ ok: true, ...(req.url === "/packs" ? { packs: [] } : {}) }));
});
await new Promise(resolve => bridge.listen(0, "127.0.0.1", resolve));

const child = spawn(process.execPath, [path.join(here, "index.mjs")], {
  env: {
    ...process.env,
    HOME: temp,
    USERPROFILE: temp,
    AGENT_WALLPAPER_URL: "http://127.0.0.1:" + bridge.address().port
  },
  stdio: ["pipe", "pipe", "pipe"]
});
let stderr = "";
child.stderr.on("data", chunk => { stderr += chunk; });
const pending = new Map();
let nextId = 1;
let protocolError;
readline.createInterface({ input: child.stdout }).on("line", line => {
  try {
    const message = JSON.parse(line);
    assert.equal(message.jsonrpc, "2.0");
    const waiter = pending.get(message.id);
    assert(waiter, "Unexpected response: " + line);
    pending.delete(message.id);
    clearTimeout(waiter.timer);
    waiter.resolve(message);
  } catch (e) {
    protocolError = e;
  }
});

function rpc(method, params = {}) {
  const id = nextId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("Timed out: " + method + "\n" + stderr)), 180000);
    pending.set(id, { resolve, timer });
    child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
  });
}
async function call(name, args = {}, expectError = false) {
  const response = await rpc("tools/call", { name, arguments: args });
  assert.equal(response.error, undefined, JSON.stringify(response.error));
  assert.equal(Boolean(response.result.isError), expectError, JSON.stringify(response.result));
  return response.result.structuredContent ?? response.result.content[0].text;
}

try {
  const init = await rpc("initialize", {
    protocolVersion: "2025-06-18",
    capabilities: {},
    clientInfo: { name: "smoke-test", version: "1.0.0" }
  });
  assert.equal(init.error, undefined);
  assert.equal(init.result.protocolVersion, "2025-06-18");
  assert.equal(init.result.serverInfo.name, "agent-live-wallpaper");
  child.stdin.write(JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) + "\n");

  const listed = await rpc("tools/list");
  assert.equal(listed.error, undefined);
  const expected = [
    "wallpaper_set_state", "wallpaper_set_environment", "wallpaper_list_packs",
     "wallpaper_install_pack", "wallpaper_control_bgm",
    "get_status", "control_pet", "set_mode", "set_wallpaper_enabled",
    "set_audio_enabled", "wallpaper_validate_pack"
  ];
  assert.deepEqual(listed.result.tools.map(t => t.name).sort(), [...expected].sort());
  const env = listed.result.tools.find(t => t.name === "wallpaper_set_environment").inputSchema;
  assert.deepEqual(Object.keys(env.properties), ["sky_mode", "weather", "interior_lighting"]);
  assert.deepEqual(env.properties.sky_mode.enum, ["auto", "dawn", "day", "sunset", "night"]);
  assert.deepEqual(env.properties.weather.enum, ["auto", "sunny", "cloudy", "rainy", "thunderstorm", "snowy"]);
  assert.deepEqual(env.properties.interior_lighting.enum, ["auto", "natural", "warm_lamps", "dim_focus", "off"]);
  assert.deepEqual((await rpc("ping")).result, {});

  await call("wallpaper_set_state", { state: "working", agent: "test" });
  assert.deepEqual(requests.at(-1), { method: "POST", path: "/event", body: { state: "working", agent: "test" } });

  for (const body of [
    { sky_mode: "day", weather: "thunderstorm", interior_lighting: "warm_lamps" },
    { sky_mode: "night" },
    { weather: "snowy" },
    { interior_lighting: "off" }
  ]) {
    await call("wallpaper_set_environment", body);
    assert.deepEqual(requests.at(-1), { method: "POST", path: "/environment", body });
  }
  await call("wallpaper_set_environment", {}, true);
  await call("wallpaper_set_environment", { weather: "invalid" }, true);
  await call("wallpaper_set_state", { state: "invalid" }, true);

  const mappings = [
    ["get_status", {}, "GET", "/status", undefined],
    ["control_pet", { pack: "cyber_pet" }, "POST", "/pet", { pack: "cyber_pet" }],
    ["control_pet", {}, "GET", "/pet", undefined],
    ["control_pet", { enabled: true, size: "large", movementMode: "follow", clickThrough: false }, "POST", "/pet", { enabled: true, size: "large", movementMode: "follow", clickThrough: false }],
    ["control_pet", { width: 460 }, "POST", "/pet", { size: "xl" }],
    ["control_pet", { click: true }, "POST", "/pet", { click: true }],
    ["control_pet", { poke: true }, "POST", "/pet", { poke: true }],
    ["control_pet", { state: "crouch", movementMode: "stay" }, "POST", "/pet", { state: "crouch", movementMode: "stay" }],
    ["control_pet", { enabled: false, movementMode: "roam" }, "POST", "/pet", { enabled: false, movementMode: "roam" }],
    ["set_mode", { mode: "layered" }, "POST", "/mode", { layered: true }],
    ["set_mode", { mode: "classic" }, "POST", "/mode", { layered: false }],
    ["set_wallpaper_enabled", { enabled: false }, "POST", "/wallpaper", { enabled: false }],
    ["set_wallpaper_enabled", { enabled: true }, "POST", "/wallpaper", { enabled: true }],
    ["set_audio_enabled", { enabled: true }, "POST", "/audio", { enabled: true }],
    ["set_audio_enabled", { enabled: false }, "POST", "/audio", { enabled: false }],
    ["wallpaper_set_state", { state: "stretch" }, "POST", "/event", { state: "stretch" }]
  ];
  for (const [name, args, method, route, body] of mappings) {
    await call(name, args);
    assert.deepEqual(requests.at(-1), { method, path: route, body });
  }
  await call("control_pet", { width: 250 }, true);
  await call("control_pet", { width: 220, size: "small" }, true);
  await call("set_mode", { mode: "invalid" }, true);
  await call("set_wallpaper_enabled", { enabled: "false" }, true);

  await call("wallpaper_list_packs");
  assert.equal(requests.at(-1).path, "/packs");

  const audio = path.join(temp, "music.mp3");
  await fs.writeFile(audio, "test");
  await call("wallpaper_control_bgm", { action: "load", path: audio, volume: 0.4 });
  assert.deepEqual(requests.at(-1), { method: "POST", path: "/bgm", body: { action: "load", path: audio, volume: 0.4 } });
  await call("wallpaper_control_bgm", { action: "set_volume", volume: 2 }, true);

  // Use the repository pack when its release videos are present; otherwise build a fixture.
  const source = path.join(temp, "source");
  const original = path.join(repo, "packs", "office_2k_v1");
  let hasVideos = true;
  try { await fs.access(path.join(original, "clips", "idle.mp4")); } catch { hasVideos = false; }

  if (hasVideos) {
    await fs.cp(original, source, { recursive: true });
  } else {
    await fs.cp(original, source, { recursive: true });
    await fs.mkdir(path.join(source, "clips"), { recursive: true });
    const machine = JSON.parse(await fs.readFile(path.join(source, "STATE_MACHINE.json"), "utf8"));
    for (const state of Object.values(machine.states)) {
      await fs.writeFile(path.join(source, state.file), Buffer.from([0, 0, 0, 12, 102, 116, 121, 112, 105, 115, 111, 109]));
    }
  }

  if (hasVideos) {
    const installed = await call("wallpaper_install_pack", { pack_dir: source, slug: "test_pack" });
    assert.equal(installed.installed, true);
    assert.equal(installed.activated, true);
    assert.deepEqual(requests.at(-1), {
      method: "POST", path: "/packs/activate",
      body: { slug: "test_pack", path: installed.path }
    });
    await call("wallpaper_install_pack", { pack_dir: source, slug: "test_pack" }, true);
    await call("wallpaper_install_pack", { pack_dir: source, slug: "../escape" }, true);
    const replaced = await call("wallpaper_install_pack", { pack_dir: source, slug: "test_pack", overwrite: true, activate: false });
    assert.equal(replaced.activated, false);
    await call("wallpaper_install_pack", { pack_dir: installed.path, slug: "test_pack" });

    missingRoutes = true;
    const fallback = await call("wallpaper_list_packs");
    assert.equal(fallback.source, "filesystem");
    assert(fallback.packs.some(p => p.slug === "test_pack" && p.complete));
    const failedActivation = await call("wallpaper_install_pack", { pack_dir: source, slug: "offline_pack" }, true);
    assert.equal(failedActivation.installed, true);
    assert.equal(failedActivation.activated, false);
    missingRoutes = false;

    if (process.platform === "darwin") {
      const valid = await call("wallpaper_validate_pack", { pack_dir: source });
      assert.equal(valid.valid, true);
      const mutations = [
        ["layered/desk_idle_loop.mov", "corrupt"],
        ["layered/desk_idle_loop.mov", "opaque"],
        ["layered/room_clean_2k.jpg", "corrupt"],
        ["layered/desk_stretch.mov", "missing"]
      ];
      for (const [relative, kind] of mutations) {
        const file = path.join(source, relative);
        const saved = await fs.readFile(file);
        try {
          if (kind === "corrupt") await fs.writeFile(file, Buffer.concat([saved.subarray(0, 32), Buffer.from("broken")]));
          else if (kind === "opaque") await fs.copyFile(path.join(source, "clips", "idle.mp4"), file);
          else await fs.unlink(file);
          const message = await call("wallpaper_install_pack", { pack_dir: source, slug: "invalid_layer", activate: false }, true);
          console.error("Rejected " + kind + " " + relative + ": " + message);
          await assert.rejects(fs.access(path.join(temp, "Library", "Application Support", "AgentLiveWallpaper", "packs", "invalid_layer")));
        } finally {
          await fs.writeFile(file, saved);
        }
      }
      const pet = path.join(repo, "packs", "desktop_pet_v1");
      let petExists = false;
      try { await fs.access(path.join(pet, "idle.mov")); petExists = true; } catch {}
      if (petExists) {
        const result = await call("wallpaper_validate_pack", { pack_dir: pet, type: "desktop_pet" });
        assert.equal(result.clips.length, 7);
      }
    }
    await fs.unlink(path.join(source, "clips", "idle.mp4"));
    await call("wallpaper_install_pack", { pack_dir: source, slug: "broken_pack" }, true);
    if (process.platform === "darwin") {
      for (const dir of ["clips", "masks", "lighting", "skies"]) {
        await fs.rm(path.join(source, dir), { recursive: true, force: true });
      }
      const manifest = path.join(source, "pack.json");
      const pack = JSON.parse(await fs.readFile(manifest, "utf8"));
      delete pack.clipsDir;
      pack.layered = { placement: { x: 0.6, y: 0.5, scale: -1 } };
      await fs.writeFile(manifest, JSON.stringify(pack));
      await call("wallpaper_validate_pack", { pack_dir: source }, true);
      pack.layered.placement.scale = 0.9;
      await fs.writeFile(manifest, JSON.stringify(pack));
      const config = path.join(source, "STATE_MACHINE.json");
      const machine = JSON.parse(await fs.readFile(config, "utf8"));
      for (const state of Object.values(machine.states)) delete state.file;
      await fs.writeFile(config, JSON.stringify(machine));
      const only = await call("wallpaper_install_pack", { pack_dir: source, slug: "layers_only", activate: false });
      assert(only.installed);
      missingRoutes = true;
      const listing = await call("wallpaper_list_packs");
      assert(listing.packs.some(p => p.slug === "layers_only" && p.complete));
      assert(!listing.packs.some(p => p.slug === "desktop_pet_v1"));
    }
  } else {
    console.error("Skipped installation integration checks: default release videos are not present.");
  }

  const unknown = await rpc("unknown/method");
  assert.equal(unknown.error.code, -32601);
  assert.equal(protocolError, undefined);
  assert.equal(stderr.includes("Error"), false, stderr);
  console.log("PASS: initialize, tools/list (11 tools), and MCP tool integration checks.");
} finally {
  child.stdin.end();
  child.kill();
  bridge.closeAllConnections?.();
  await new Promise(resolve => bridge.close(resolve));
  await fs.rm(temp, { recursive: true, force: true });
}
