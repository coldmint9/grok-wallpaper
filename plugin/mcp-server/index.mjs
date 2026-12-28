#!/usr/bin/env node
import fs from "node:fs/promises";
import path from "node:path";
import os from "node:os";
import readline from "node:readline";
import { fileURLToPath } from "node:url";
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);
const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const STATES = ["waking", "idle", "listening", "thinking", "searching", "loading", "working", "writing", "celebrate"];
const TIMES = ["auto", "dawn", "day", "sunset", "night"];
const INTERIOR = ["auto", "natural", "warm_lamps", "dim_focus", "off"];
const WEATHER = ["auto", "sunny", "cloudy", "rainy", "thunderstorm", "snowy"];
const SKIES = ["dawn", "day", "sunset", "night"].map(t => "skies/sky_" + t + ".jpg");
const MASK = "masks/window_glass_mask.png";
const AUDIO = new Set([".mp3", ".m4a", ".wav", ".flac", ".aac", ".aiff"]);
const VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

const isObject = v => v !== null && typeof v === "object" && !Array.isArray(v);
const assert = (condition, message) => { if (!condition) throw new Error(message); };
const home = () => os.homedir();
const installedRoot = () => path.join(home(), "Library", "Application Support", "AgentLiveWallpaper", "packs");
const expand = p => p === "~" ? home() : p.startsWith("~/") ? path.join(home(), p.slice(2)) : path.resolve(p);
const inside = (parent, child) => {
  const rel = path.relative(parent, child);
  return rel === "" || (!rel.startsWith(".." + path.sep) && rel !== ".." && !path.isAbsolute(rel));
};
async function exists(p) {
  try { await fs.lstat(p); return true; }
  catch (e) { if (e.code === "ENOENT") return false; throw e; }
}

async function request(method, route, body) {
  const base = new URL(process.env.AGENT_WALLPAPER_URL || "http://127.0.0.1:4789");
  assert(["http:", "https:"].includes(base.protocol) &&
    ["127.0.0.1", "localhost", "[::1]"].includes(base.hostname) &&
    !base.username && !base.password,
    "AGENT_WALLPAPER_URL must be a local loopback HTTP(S) URL.");
  const url = base.href.replace(/\/+$/, "") + route;
  let response;
  try {
    response = await fetch(url, {
      method,
      headers: body === undefined ? { Accept: "application/json" } : { Accept: "application/json", "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
      redirect: "error",
      signal: AbortSignal.timeout(5000)
    });
  } catch (e) {
    const error = new Error("Cannot reach AgentLiveWallpaper at " + url + ". Start the macOS app. (" + (e.cause?.code || e.message) + ")");
    error.connection = true;
    throw error;
  }
  const text = await response.text();
  let data;
  try { data = text ? JSON.parse(text) : {}; } catch { data = { message: text }; }
  if (!response.ok || (isObject(data) && data.ok === false)) {
    const hint = response.status === 404 ? " This app build does not implement " + method + " " + route + "." : "";
    const error = new Error(method + " " + route + " returned HTTP " + response.status + ": " + JSON.stringify(data) + "." + hint);
    error.status = response.status;
    throw error;
  }
  return data;
}

async function localFile(root, relative) {
  assert(typeof relative === "string" && relative.length > 0 && !path.isAbsolute(relative) &&
    !relative.includes("\\") && !relative.split("/").includes(".."),
    "Invalid pack-relative path: " + relative);
  const full = path.resolve(root, relative);
  assert(inside(root, full), "Path escapes pack: " + relative);
  let stat;
  try { stat = await fs.lstat(full); }
  catch { throw new Error("Missing pack file: " + relative); }
  assert(stat.isFile() && stat.size > 0, "Expected a non-empty regular file: " + relative);
  return full;
}

async function jsonFile(root, relative) {
  const full = await localFile(root, relative);
  try {
    const data = JSON.parse(await fs.readFile(full, "utf8"));
    assert(isObject(data), relative + " must contain a JSON object.");
    return data;
  } catch (e) { throw new Error("Invalid " + relative + ": " + e.message); }
}

async function header(file, length = 32) {
  const handle = await fs.open(file, "r");
  try {
    const buffer = Buffer.alloc(length);
    const { bytesRead } = await handle.read(buffer, 0, length, 0);
    return buffer.subarray(0, bytesRead);
  } finally { await handle.close(); }
}

async function checkTree(dir) {
  for (const entry of await fs.readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) await checkTree(full);
    else assert(entry.isFile(), "Packs may only contain regular files and directories (no symbolic links): " + full);
  }
}

let ffprobeAvailable;
async function probe(file) {
  if (ffprobeAvailable === false) return null;
  try {
    const { stdout } = await execFileAsync("ffprobe", [
      "-v", "error", "-select_streams", "v:0",
      "-show_entries", "stream=codec_name,width,height",
      "-of", "json", file
    ], { timeout: 15000, maxBuffer: 1024 * 1024 });
    ffprobeAvailable = true;
    const stream = JSON.parse(stdout).streams?.[0];
    assert(stream, "No decodable media stream: " + file);
    return stream;
  } catch (e) {
    if (e.code === "ENOENT") { ffprobeAvailable = false; return null; }
    throw new Error("Invalid media " + file + ": " + e.message);
  }
}

async function validatePack(directory) {
  const root = await fs.realpath(expand(directory));
  assert((await fs.stat(root)).isDirectory(), "pack_dir must be a directory.");
  await checkTree(root);
  const pack = await jsonFile(root, "pack.json");
  const machine = await jsonFile(root, "STATE_MACHINE.json");
  for (const key of ["id", "name", "version", "aspectRatio", "stateMachine", "defaultState", "clipsDir"]) {
    assert(typeof pack[key] === "string" && pack[key].length > 0, "pack.json." + key + " must be a non-empty string.");
  }
  assert(Array.isArray(pack.resolution) && pack.resolution.length === 2 &&
    pack.resolution.every(n => Number.isInteger(n) && n > 0), "pack.json.resolution must be [width, height].");
  assert(Number.isInteger(pack.nativeFps) && pack.nativeFps > 0, "pack.json.nativeFps must be a positive integer.");
  assert(Array.isArray(pack.supportedFpsOptions) && pack.supportedFpsOptions.every(Number.isInteger), "pack.json.supportedFpsOptions must be an integer array.");
  assert(pack.stateMachine === "STATE_MACHINE.json", "The app requires stateMachine to be STATE_MACHINE.json.");
  assert(pack.clipsDir === "clips", "clipsDir must be clips.");
  assert(Array.isArray(pack.states) && pack.states.length > 0 &&
    pack.states.every(s => typeof s === "string") &&
    new Set(pack.states).size === pack.states.length, "pack.json.states must be a non-empty array of unique state names.");
  assert(typeof machine.name === "string" && typeof machine.version === "string" && isObject(machine.states),
    "STATE_MACHINE.json requires name, version, and a states object.");
  assert(pack.defaultState === "idle" || pack.states.includes(pack.defaultState), "Unknown defaultState.");
  assert(pack.states.includes("idle"), "The pack must include an idle state.");
  assert(pack.states.includes(pack.defaultState), "Unknown defaultState.");

  const names = Object.keys(machine.states);
  assert(names.length === pack.states.length && pack.states.every(s => Object.hasOwn(machine.states, s)),
    "States in pack.json and STATE_MACHINE.json do not match.");
  if (machine.fps !== undefined) assert(Number.isInteger(machine.fps), "STATE_MACHINE.json.fps must be an integer.");
  if (machine.resolution !== undefined) assert(Array.isArray(machine.resolution) && machine.resolution.every(Number.isInteger), "STATE_MACHINE.json.resolution must be an integer array.");
  if (machine.clip_duration_s !== undefined) assert(typeof machine.clip_duration_s === "number", "clip_duration_s must be a number.");
  for (const key of ["aspect_ratio"]) if (machine[key] !== undefined) assert(typeof machine[key] === "string", key + " must be a string.");
  if (machine.default_flow !== undefined) assert(Array.isArray(machine.default_flow) && machine.default_flow.every(s => names.includes(s)), "default_flow contains an unknown state.");
  if (machine.bot_integration !== undefined) assert(isObject(machine.bot_integration) && Object.values(machine.bot_integration).every(s => names.includes(s)), "bot_integration must map events to existing states.");
  if (machine.seamless !== undefined) {
    assert(isObject(machine.seamless), "seamless must be an object.");
    for (const key of ["method", "hub_pose_idle", "hub_pose_work"]) {
      if (machine.seamless[key] !== undefined) assert(typeof machine.seamless[key] === "string", "seamless." + key + " must be a string.");
    }
    for (const key of ["fade_in_out_s", "recommended_crossfade_s"]) {
      if (machine.seamless[key] !== undefined) assert(typeof machine.seamless[key] === "number", "seamless." + key + " must be a number.");
    }
  }

  const referenced = new Set();
  for (const name of names) {
    const state = machine.states[name];
    assert(isObject(state) && typeof state.file === "string" && typeof state.loopable === "boolean",
      "State " + name + " requires file and loopable.");
    assert(state.file.startsWith("clips/") && state.file.endsWith(".mp4"), "State " + name + " must reference clips/*.mp4.");
    for (const key of ["description", "grokbot_state"]) {
      if (state[key] !== undefined) assert(typeof state[key] === "string", name + "." + key + " must be a string.");
    }
    if (state.transitions_to !== undefined) {
      // The default pack may reference legacy targets such as "poweringDown".
    assert(Array.isArray(state.transitions_to) && state.transitions_to.every(s => typeof s === "string"),
        "State " + name + " transitions_to must be an array of strings.");
    }
    referenced.add(state.file);
  }

  const warnings = [];
  for (const relative of referenced) {
    const file = await localFile(root, relative);
    const h = await header(file);
    assert(h.length >= 12 && h.toString("ascii", 4, 8) === "ftyp", "Not an MP4 file: " + relative);
  }
  // Probe in small batches to limit CPU and memory use.
  const videos = [...referenced];
  for (let i = 0; i < videos.length; i += 3) {
    await Promise.all(videos.slice(i, i + 3).map(async relative => {
      const info = await probe(path.join(root, relative));
      if (info) {
        assert(info.codec_name === "h264" || info.codec_name === "hevc", relative + " must use H.264 or HEVC.");
        assert(info.width === pack.resolution[0] && info.height === pack.resolution[1],
          relative + " resolution does not match pack.json.");
      }
    }));
  }

  const layered = pack.layeredWindowSkySupported === true || pack.weatherEffectsSupported === true ||
    await exists(path.join(root, "skies")) || await exists(path.join(root, MASK));
  if (layered) {
    for (const relative of [...SKIES, MASK]) {
      const file = await localFile(root, relative);
      const h = await header(file);
      if (relative === MASK) {
        assert(h.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10])), "Invalid PNG: " + relative);
      } else {
        assert(h[0] === 0xff && h[1] === 0xd8 && h[2] === 0xff, "Invalid JPEG: " + relative);
      }
      const info = await probe(file);
      if (info) assert(info.width === pack.resolution[0] && info.height === pack.resolution[1],
        relative + " resolution does not match pack.json.");
    }
  }
  if (ffprobeAvailable === false) warnings.push("ffprobe is not installed; only file signatures were checked. Install FFmpeg for full media validation.");
  return { root, pack, warnings };
}

async function scan(root, source) {
  let entries;
  try { entries = await fs.readdir(root, { withFileTypes: true }); }
  catch (e) { if (e.code === "ENOENT") return []; throw e; }
  const result = [];
  for (const entry of entries.sort((a, b) => a.name.localeCompare(b.name))) {
    if (!entry.isDirectory() || entry.name.startsWith(".")) continue;
    const dir = path.join(root, entry.name);
    try {
      const pack = await jsonFile(dir, "pack.json");
      const machine = await jsonFile(dir, "STATE_MACHINE.json");
      let complete = isObject(machine.states);
      for (const state of Object.values(machine.states || {})) {
        try { await localFile(dir, state.file); } catch { complete = false; }
      }
      result.push({ slug: entry.name, id: pack.id, name: pack.name, version: pack.version, path: dir, source, complete });
    } catch (e) {
      result.push({ slug: entry.name, path: dir, source, complete: false, error: e.message });
    }
  }
  return result;
}

async function listPacks() {
  try {
    const remote = await request("GET", "/packs");
    return { source: "app", ...(isObject(remote) ? remote : { packs: remote }) };
  } catch (e) {
    if (!e.connection && e.status !== 404) throw e;
    return {
      source: "filesystem",
      warning: e.message,
      packs: [
        ...await scan(installedRoot(), "installed"),
        ...await scan(path.join(repoRoot, "packs"), "repository")
      ]
    };
  }
}

async function installPack({ pack_dir, slug, activate = true, overwrite = false }) {
  const { root, pack, warnings } = await validatePack(pack_dir);
  const base = installedRoot();
  await fs.mkdir(base, { recursive: true });
  const realBase = await fs.realpath(base);
  const destination = path.join(realBase, slug);

  if (root !== destination) {
    assert(!inside(root, realBase) && !inside(destination, root), "Source and destination directories overlap.");
    const present = await exists(destination);
    assert(!present || overwrite, "Pack '" + slug + "' is already installed. Choose another slug or set overwrite=true.");
    if (present) {
      const stat = await fs.lstat(destination);
      assert(stat.isDirectory() && !stat.isSymbolicLink(), "Existing destination is not a regular directory.");
    }
    const temp = await fs.mkdtemp(path.join(realBase, ".install-"));
    const staged = path.join(temp, "pack");
    const backup = path.join(temp, "backup");
    let keepBackup = false;
    try {
      await fs.cp(root, staged, {
        recursive: true,
        errorOnExist: true,
        force: false,
        verbatimSymlinks: true,
        filter: async src => {
          if (path.basename(src) === ".DS_Store") return false;
          const stat = await fs.lstat(src);
          assert(stat.isFile() || stat.isDirectory(), "Unsupported file in pack: " + src);
          return true;
        }
      });
      await checkTree(staged);
      if (present) await fs.rename(destination, backup);
      try {
        await fs.rename(staged, destination);
      } catch (e) {
        if (present) {
          try { await fs.rename(backup, destination); }
          catch { keepBackup = true; }
        }
        throw e;
      }
    } finally {
      if (!keepBackup) await fs.rm(temp, { recursive: true, force: true });
    }
  }

  const result = { ok: true, installed: true, activated: false, slug, name: pack.name, path: destination };
  if (warnings.length) result.warnings = warnings;
  if (activate) {
    try {
      result.app = await request("POST", "/packs/activate", { slug, path: destination });
      result.activated = true;
    } catch (e) {
      result.ok = false;
      result.error = "Pack was installed but could not be activated: " + e.message +
        " You can open this folder with the app's menu-bar custom pack option, or retry installation using this installed path.";
    }
  }
  return result;
}

async function controlBgm(args) {
  const body = { action: args.action };
  if (args.action === "load") {
    assert(args.path, "load requires path to an audio file or folder.");
    const file = expand(args.path);
    const stat = await fs.stat(file);
    if (stat.isDirectory()) {
      const entries = await fs.readdir(file, { withFileTypes: true });
      assert(entries.some(e => e.isFile() && !e.name.startsWith(".") && AUDIO.has(path.extname(e.name).toLowerCase())),
        "The folder contains no supported audio files.");
    } else {
      assert(stat.isFile() && AUDIO.has(path.extname(file).toLowerCase()), "Unsupported audio file. Use mp3, m4a, wav, flac, aac, or aiff.");
    }
    body.path = file;
  } else {
    assert(args.path === undefined, "path is only valid with action=load.");
  }
  if (args.action === "set_volume") assert(args.volume !== undefined, "set_volume requires volume between 0 and 1.");
  if (args.volume !== undefined) {
    assert(args.action === "set_volume" || args.action === "load", "volume is only valid with set_volume or load.");
    body.volume = args.volume;
  }
  return request("POST", "/bgm", body);
}

const schema = (properties, required = []) => ({ type: "object", properties, required, additionalProperties: false });
let installQueue = Promise.resolve();
const tools = [
  {
    name: "wallpaper_set_state",
    description: "Switch the desktop character animation to match an AI agent's activity. The app crossfades to the requested state.",
    inputSchema: schema({
      state: { type: "string", enum: STATES, description: "Agent activity to display." },
      agent: { type: "string", description: "Optional name of the agent sending the event." }
    }, ["state"]),
    run: args => request("POST", "/event", args)
  },
  {
    name: "wallpaper_set_environment",
    description: "Independently control three environment axes: exterior time of day, exterior weather, and interior lighting. Any combination is allowed. Send any non-empty subset; omitted settings remain unchanged. For example, combine sky_mode=day, weather=thunderstorm, and interior_lighting=warm_lamps.",
    inputSchema: {
      ...schema({
        sky_mode: { type: "string", enum: TIMES, description: "Exterior time of day and skyline. auto follows the Mac's local time." },
        weather: { type: "string", enum: WEATHER, description: "Exterior weather and window particles, independent of time and interior lighting. auto follows live local weather." },
        interior_lighting: { type: "string", enum: INTERIOR, description: "Interior room lighting, independent of sky and weather. auto follows local conditions; natural keeps natural light; warm_lamps turns on warm lamps; dim_focus uses dim focused lighting; off disables interior lighting effects." }
      }),
      minProperties: 1
    },
    run: args => request("POST", "/environment", args)
  },
  {
    name: "wallpaper_list_packs",
    description: "List installed wallpaper packs. If the app is unavailable, scan the local user pack directory and this repository.",
    inputSchema: schema({}),
    annotations: { readOnlyHint: true },
    run: () => listPacks()
  },
  {
    name: "wallpaper_install_pack",
    description: "Validate and install a local wallpaper pack into ~/Library/Application Support/AgentLiveWallpaper/packs/<slug>, then activate it without restarting the app. To reactivate an installed pack, pass its installed directory as pack_dir.",
    inputSchema: schema({
      pack_dir: { type: "string", minLength: 1, description: "Directory containing pack.json, STATE_MACHINE.json, and clips/ on the Mac." },
      slug: { type: "string", pattern: "^[a-z0-9][a-z0-9_-]{0,63}$", description: "Unique lowercase installation name, for example cyber_study." },
      activate: { type: "boolean", default: true, description: "Activate immediately after installation." },
      overwrite: { type: "boolean", default: false, description: "Replace an existing pack with the same slug. Only use when the user wants to replace it." }
    }, ["pack_dir", "slug"]),
    run: args => {
      const task = installQueue.then(() => installPack(args));
      installQueue = task.catch(() => {});
      return task;
    }
  },
  {
    name: "wallpaper_control_bgm",
    description: "Control local background music: play, pause, skip to the next track, change volume, or load an audio file or folder and start playing.",
    inputSchema: schema({
      action: { type: "string", enum: ["play", "pause", "next", "set_volume", "load"] },
      path: { type: "string", minLength: 1, description: "Local audio file or folder on the Mac; required for load." },
      volume: { type: "number", minimum: 0, maximum: 1, description: "Volume from 0 (mute) to 1; required for set_volume." }
    }, ["action"]),
    run: controlBgm
  }
];

function validateArgs(s, args) {
  assert(isObject(args), "Tool arguments must be an object.");
  for (const key of s.required || []) assert(Object.hasOwn(args, key), "Missing required argument: " + key);
  if (s.minProperties) assert(Object.keys(args).length >= s.minProperties, "Provide at least one setting.");
  for (const [key, value] of Object.entries(args)) {
    assert(Object.hasOwn(s.properties, key), "Unknown argument: " + key);
    const p = s.properties[key];
    assert(typeof value === p.type && (p.type !== "number" || Number.isFinite(value)), key + " must be a " + p.type + ".");
    if (p.enum) assert(p.enum.includes(value), key + " must be one of: " + p.enum.join(", "));
    if (p.minimum !== undefined) assert(value >= p.minimum, key + " must be >= " + p.minimum);
    if (p.maximum !== undefined) assert(value <= p.maximum, key + " must be <= " + p.maximum);
    if (p.minLength !== undefined) assert(value.length >= p.minLength, key + " must not be empty.");
    if (p.pattern) assert(new RegExp(p.pattern).test(value), "Invalid " + key + ".");
  }
}

function send(message) {
  process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\n");
}
class RpcError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}

async function handle(message) {
  if (!isObject(message) || message.jsonrpc !== "2.0" || typeof message.method !== "string") {
    // Ignore JSON-RPC responses; this server does not issue requests.
    if (isObject(message) && message.jsonrpc === "2.0" && ("result" in message || "error" in message)) return;
    send({ id: null, error: { code: -32600, message: "Invalid Request" } });
    return;
  }
  const notification = !Object.hasOwn(message, "id");
  if (notification) return;
  const { id, method, params = {} } = message;
  try {
    let result;
    switch (method) {
      case "initialize":
        if (!isObject(params)) throw new RpcError(-32602, "Invalid initialize parameters.");
        result = {
          protocolVersion: VERSIONS.includes(params.protocolVersion) ? params.protocolVersion : VERSIONS[0],
          capabilities: { tools: { listChanged: false } },
          serverInfo: { name: "agent-live-wallpaper", version: "1.0.0" },
          instructions: "Control the local AgentLiveWallpaper macOS app. Use the create-wallpaper-pack skill to generate a custom scene."
        };
        break;
      case "ping":
        result = {};
        break;
      case "tools/list":
        result = {
          tools: tools.map(({ run, annotations, ...tool }) => ({
            ...tool,
            annotations: { readOnlyHint: false, openWorldHint: false, ...annotations }
          }))
        };
        break;
      case "tools/call": {
        if (!isObject(params)) throw new RpcError(-32602, "Invalid tool parameters.");
        const tool = tools.find(t => t.name === params.name);
        if (!tool) throw new RpcError(-32602, "Unknown tool: " + params.name);
        try {
          const args = params.arguments ?? {};
          validateArgs(tool.inputSchema, args);
          const data = await tool.run(args);
          result = {
            content: [{ type: "text", text: JSON.stringify(data, null, 2) }],
            ...(isObject(data) ? { structuredContent: data } : {}),
            isError: isObject(data) && data.ok === false
          };
        } catch (e) {
          result = { content: [{ type: "text", text: e.message }], isError: true };
        }
        break;
      }
      default:
        throw new RpcError(-32601, "Method not found: " + method);
    }
    send({ id, result });
  } catch (e) {
    send({ id, error: { code: e.code && typeof e.code === "number" ? e.code : -32603, message: e.message } });
  }
}

const pending = new Set();
const lines = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
lines.on("line", line => {
  if (!line.trim()) return;
  let message;
  try { message = JSON.parse(line); }
  catch {
    send({ id: null, error: { code: -32700, message: "Parse error" } });
    return;
  }
  const task = handle(message).catch(e => console.error(e));
  pending.add(task);
  task.finally(() => pending.delete(task));
});
lines.on("close", async () => { await Promise.allSettled([...pending]); });
