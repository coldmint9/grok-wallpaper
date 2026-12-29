#!/usr/bin/env node
import fs from "node:fs/promises";
import path from "node:path";
import os from "node:os";
import readline from "node:readline";
import { fileURLToPath } from "node:url";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { validateNative } from "./native-media.mjs";

const execFileAsync = promisify(execFile);
const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const STATES = ["waking", "idle", "listening", "thinking", "searching", "loading", "working", "writing", "celebrate", "stretch", "error"];
const TIMES = ["auto", "dawn", "day", "sunset", "night"];
const INTERIOR = ["auto", "natural", "warm_lamps", "dim_focus", "off"];
const WEATHER = ["auto", "sunny", "cloudy", "rainy", "thunderstorm", "snowy"];
const SKIES = ["dawn", "day", "sunset", "night"].map(t => "skies/sky_" + t + ".jpg");
const MASK = "masks/window_glass_mask.png";
const AUDIO = new Set([".mp3", ".m4a", ".wav", ".flac", ".aac", ".aiff"]);
const DESK_CLIPS = ["desk_idle_loop", "desk_typing_focused", "desk_thinking_crossed", "desk_stretch", "desk_done_cheer"];
const PET_CLIPS = ["idle", "walk_cycle", "crouch", "thinking", "working", "speaking", "celebrating"];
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

async function hasMP4(root) {
  const dir = path.join(root, "clips");
  return await exists(dir) && (await fs.readdir(dir)).some(name => /\.mp4$/i.test(name));
}

function validatePlacement(layered) {
  if (layered === undefined) return;
  assert(isObject(layered), "pack.json.layered must be an object.");
  const { characterRect, placement } = layered;
  if (characterRect === undefined && placement === undefined) return;
  assert(characterRect === undefined || placement === undefined, "Choose characterRect or placement.");
  const p = characterRect ?? placement;
  const unit = n => Number.isFinite(n) && n >= 0 && n <= 1;
  assert(isObject(p) && unit(p.x) && unit(p.y), "Placement requires normalized x and y.");
  if (p.width !== undefined || p.height !== undefined) {
    assert(p.scale === undefined && unit(p.width) && unit(p.height) && p.width > 0 && p.height > 0 &&
      p.x + p.width <= 1 && p.y + p.height <= 1, "Invalid normalized character rectangle.");
  } else if (p.scale !== undefined) {
    assert(Number.isFinite(p.scale) && p.scale > 0 && p.scale <= 4, "Placement scale must be in (0, 4].");
  }
}

async function validatePack(directory) {
  const root = await fs.realpath(expand(directory));
  assert((await fs.stat(root)).isDirectory(), "pack_dir must be a directory.");
  await checkTree(root);
  const pack = await jsonFile(root, "pack.json");
  const machine = await jsonFile(root, "STATE_MACHINE.json");
  assert(pack.type !== "desktop_pet", "Select desktop_pet validation for pet packs.");
  const hasCharacterLayers = await exists(path.join(root, "layered"));
  const classic = !hasCharacterLayers || await hasMP4(root);
  validatePlacement(pack.layered);
  for (const key of ["id", "name", "version", "aspectRatio", "stateMachine", "defaultState"]) {
    assert(typeof pack[key] === "string" && pack[key].length > 0, "pack.json." + key + " must be a non-empty string.");
  }
  assert(Array.isArray(pack.resolution) && pack.resolution.length === 2 &&
    pack.resolution.every(n => Number.isInteger(n) && n > 0), "pack.json.resolution must be [width, height].");
  assert(Number.isInteger(pack.nativeFps) && pack.nativeFps > 0, "pack.json.nativeFps must be a positive integer.");
  assert(Array.isArray(pack.supportedFpsOptions) && pack.supportedFpsOptions.every(Number.isInteger), "pack.json.supportedFpsOptions must be an integer array.");
  assert(pack.stateMachine === "STATE_MACHINE.json", "The app requires stateMachine to be STATE_MACHINE.json.");
  assert((!classic && pack.clipsDir === undefined) || pack.clipsDir === "clips", "clipsDir must be clips.");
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
    assert(isObject(state) && (!classic || typeof state.file === "string") && typeof state.loopable === "boolean",
      "State " + name + " requires file and loopable.");
    if (classic) assert(state.file.startsWith("clips/") && state.file.endsWith(".mp4"), "State " + name + " must reference clips/*.mp4.");
    for (const key of ["description", "grokbot_state"]) {
      if (state[key] !== undefined) assert(typeof state[key] === "string", name + "." + key + " must be a string.");
    }
    if (state.transitions_to !== undefined) {
      // The default pack may reference legacy targets such as "poweringDown".
    assert(Array.isArray(state.transitions_to) && state.transitions_to.every(s => typeof s === "string"),
        "State " + name + " transitions_to must be an array of strings.");
    }
    if (classic) referenced.add(state.file);
    else assert(state.file === undefined || typeof state.file === "string", "Invalid state file.");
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

  const layered = await exists(path.join(root, "skies")) || (classic &&
    (pack.layeredWindowSkySupported === true || pack.weatherEffectsSupported === true || await exists(path.join(root, MASK))));
  if (layered) {
    for (const relative of classic ? [...SKIES, MASK] : SKIES) {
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
  const items = [];
  const add = async (relative, kind, resolution) => {
    const file = await localFile(root, relative);
    items.push({ path: file, relative, kind, resolution });
  };
  for (const relative of videos) await add(relative, "video", pack.resolution);
  if (layered) {
    for (const relative of SKIES) await add(relative, "image", pack.resolution);
    if (classic) await add(MASK, "mask", pack.resolution);
  }

  if (hasCharacterLayers) {
    const layerDir = path.join(root, "layered");
    assert((await fs.stat(layerDir)).isDirectory(), "layered must be a directory.");
    await add("layered/room_clean_2k.jpg", "image", pack.resolution);
    await add("layered/window_glass_mask_layered.png", "mask", pack.resolution);
    await add("layered/layered_lights_on_add.png", "image", pack.resolution);
    await add("layered/layered_lights_off_mul.png", "image", pack.resolution);
    for (const name of DESK_CLIPS) await add("layered/" + name + ".mov", "alpha");
    for (const name of await fs.readdir(layerDir)) {
      if (name.toLowerCase().endsWith(".mov") && !DESK_CLIPS.includes(name.slice(0, -4))) {
        await add("layered/" + name, "alpha");
      }
    }
    for (const name of ["typing_loop.m4a", "cheer_clap.m4a"]) {
      const relative = "layered/audio/" + name;
      if (await exists(path.join(root, relative))) await add(relative, "audio");
    }
  }

  const checked = new Set(items.map(i => i.relative));
  async function collectImages(dir) {
    for (const entry of await fs.readdir(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) await collectImages(full);
      else if (/\.(png|jpe?g)$/i.test(entry.name)) {
        const relative = path.relative(root, full).split(path.sep).join("/");
        if (!checked.has(relative)) {
          const aligned = relative.startsWith("lighting/") || relative.startsWith("masks/") ||
            (relative.startsWith("layered/") && relative.split("/").length === 2);
          await add(relative, "image", aligned ? pack.resolution : undefined);
          checked.add(relative);
        }
      }
    }
  }
  await collectImages(root);

  if (process.platform === "darwin") {
    const results = await validateNative(items);
    let characterSize;
    for (let i = 0; i < items.length; i++) {
      if (items[i].kind !== "alpha") continue;
      const result = results[i];
      const size = [result.width, result.height];
      if (!characterSize) characterSize = size;
      assert(size[0] === characterSize[0] && size[1] === characterSize[1],
        items[i].relative + " dimensions differ from the other layered character videos.");
      if (Math.abs(result.fps - 24) > 0.1) {
        warnings.push(items[i].relative + " is " + result.fps + " fps; layered character videos should be 24 fps.");
      }
    }
  } else {
    assert(!hasCharacterLayers, "Installing layered character packs requires macOS for native alpha validation.");
    if (ffprobeAvailable === false) warnings.push("ffprobe is not installed; only file signatures were checked. Install FFmpeg for full media validation.");
  }
  return { root, pack, warnings };
}

async function validatePet(directory) {
  const root = await fs.realpath(expand(directory));
  assert((await fs.stat(root)).isDirectory(), "pack_dir must be a directory.");
  await checkTree(root);
  assert(process.platform === "darwin", "Desktop pet validation requires macOS.");
  const items = [];
  for (const name of PET_CLIPS) {
    const relative = name + ".mov";
    items.push({ path: await localFile(root, relative), relative, kind: "alpha" });
  }
  const results = await validateNative(items);
  for (let i = 0; i < results.length; i++) {
    const r = results[i];
    assert(r.width * 16 === r.height * 9, items[i].relative + " must have a 9:16 aspect ratio.");
    assert(r.width === results[0].width && r.height === results[0].height, "Desktop pet videos must share the same dimensions.");
  }
  return { ok: true, valid: true, type: "desktop_pet", path: root,
    clips: results.map((r, i) => ({ file: items[i].relative, width: r.width, height: r.height, frames: r.frames, duration: r.duration })) };
}

async function isPet(dir, slug) {
  if (slug === "desktop_pet_v1") return true;
  if (await exists(path.join(dir, "pack.json")) && (await jsonFile(dir, "pack.json")).type === "desktop_pet") return true;
  const names = await fs.readdir(dir);
  return names.some(name => /^(pet_.*|walk_cycle)\.mov$/i.test(name)) &&
    !await hasMP4(dir) && !await exists(path.join(dir, "layered", "room_clean_2k.jpg"));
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
      if (await isPet(dir, entry.name)) continue;
      const pack = await jsonFile(dir, "pack.json");
      const machine = await jsonFile(dir, "STATE_MACHINE.json");
      let complete = isObject(machine.states);
      validatePlacement(pack.layered);
      if (await exists(path.join(dir, "layered"))) {
        for (const file of ["room_clean_2k.jpg", "window_glass_mask_layered.png", "layered_lights_on_add.png",
          "layered_lights_off_mul.png", ...DESK_CLIPS.map(name => name + ".mov")]) await localFile(dir, "layered/" + file);
      } else if (!await hasMP4(dir)) complete = false;
      if (await hasMP4(dir)) for (const state of Object.values(machine.states || {})) {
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
    const data = isObject(remote) ? remote : { packs: remote };
    if (Array.isArray(data.packs)) {
      const packs = [];
      for (const item of data.packs) {
        if (item?.type === "desktop_pet" || item?.slug === "desktop_pet_v1") continue;
        if (typeof item?.path === "string" && await isPet(item.path, item.slug).catch(() => false)) continue;
        packs.push(item);
      }
      return { source: "app", ...data, packs };
    }
    return { source: "app", ...data };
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


import fsSync from "node:fs";

const pluginRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

function whichSync(name) {
  const dirs = (process.env.PATH || "").split(path.delimiter).filter(Boolean);
  dirs.push("/opt/homebrew/bin", "/usr/local/bin", path.join(home(), ".local/bin"));
  for (const dir of dirs) {
    const candidate = path.join(dir, name);
    try {
      fsSync.accessSync(candidate, fsSync.constants.X_OK);
      return candidate;
    } catch {}
  }
  return null;
}

async function runProcess(command, args, timeout = 20 * 60 * 1000) {
  try {
    const { stdout, stderr } = await execFileAsync(command, args, { timeout, maxBuffer: 32 * 1024 * 1024 });
    return { stdout, stderr };
  } catch (e) {
    const detail = (e.stderr || e.stdout || e.message || "").toString().trim();
    throw new Error(command + " failed: " + detail);
  }
}

function parseJsonOutput(text) {
  const lines = text.trim().split(/\r?\n/).filter(Boolean);
  for (let i = lines.length - 1; i >= 0; i--) {
    try { return JSON.parse(lines[i]); } catch {}
  }
  throw new Error("Pipeline script did not return JSON: " + text.slice(-800));
}

async function pythonForMatte() {
  const candidates = [
    path.join(pluginRoot, ".venv", "bin", "python"),
    path.join(home(), ".local", "share", "grok-wallpaper", "venv", "bin", "python"),
    whichSync("python3"),
    "/usr/bin/python3"
  ].filter(Boolean);
  for (const python of candidates) {
    try {
      await execFileAsync(python, ["-c", "import numpy, PIL"], { timeout: 20000 });
      return python;
    } catch {}
  }
  throw new Error("No Python with numpy and pillow was found. Run plugin/install-plugin.sh to create plugin/.venv, or install numpy, pillow and scipy.");
}

async function matteChromaVideo(args) {
  const script = path.join(pluginRoot, "scripts", "matte-chroma.py");
  assert(await exists(script), "Missing bundled script: " + script);
  const python = await pythonForMatte();
  const cli = [script, "--input", expand(args.input), "--output-dir", expand(args.output_dir), "--mode", args.mode || "loop"];
  if (args.enter_frame !== undefined) cli.push("--enter-frame", String(args.enter_frame));
  if (args.peak_frame !== undefined) cli.push("--peak-frame", String(args.peak_frame));
  // Walk cycles must never ping-pong: reversed frames make the pet moonwalk.
  let loopStyle = args.loop_style;
  if (!loopStyle && [args.input, args.output_dir, args.clip_name].some(v => typeof v === "string" && v.includes("walk_cycle"))) {
    loopStyle = "forward";
  }
  if (loopStyle) cli.push("--loop-style", loopStyle);
  if (args.clip_name) cli.push("--clip-name", args.clip_name);
  if (args.wall_clean) cli.push("--wall-clean");
  if (args.qa_sheet) cli.push("--qa-sheet", expand(args.qa_sheet));
  if (args.resize) cli.push("--resize", args.resize);
  const { stdout, stderr } = await runProcess(python, cli);
  const report = parseJsonOutput(stdout);
  if (stderr.trim()) report.stderr = stderr.trim().slice(-2000);
  return report;
}

// Measure walk_cycle foot motion and write <pack>/pet.json so each character
// walks with its own stride, facing and per-frame speed curve.
async function calibrateWalk(packDir, args) {
  const script = path.join(pluginRoot, "scripts", "calibrate-walk.py");
  if (!await exists(script)) return { ok: false, error: "Missing bundled script: " + script };
  try {
    const python = await pythonForMatte();
    const cli = [script, packDir, "--facing", args.walk_facing || "auto"];
    if (args.walk_style) cli.push("--style", args.walk_style);
    const { stdout } = await runProcess(python, cli, 20 * 60 * 1000);
    return parseJsonOutput(stdout);
  } catch (e) {
    return { ok: false, error: "Walk calibration failed: " + e.message };
  }
}

const BUILTIN_SLUGS = new Set(["office_2k_v1", "desktop_pet_v1"]);
const SLUG = /^[a-z0-9][a-z0-9_-]{0,63}$/;

function petRoot() {
  return path.join(home(), "Library", "Application Support", "AgentLiveWallpaper", "pet-packs");
}

async function copyIfPresent(from, to) {
  if (!await exists(from)) return false;
  await fs.mkdir(path.dirname(to), { recursive: true });
  await fs.cp(from, to, { recursive: true });
  return true;
}

async function findDefaultPack() {
  const candidates = [
    path.join(repoRoot, "packs", "office_2k_v1"),
    path.join(repoRoot, "release", "AgentLiveWallpaper.app", "Contents", "Resources", "packs", "office_2k_v1"),
    "/Applications/AgentLiveWallpaper.app/Contents/Resources/packs/office_2k_v1"
  ];
  for (const dir of candidates) if (await exists(path.join(dir, "layered", "room_clean_2k.jpg"))) return dir;
  return null;
}

async function sequenceDirs(root) {
  const found = [];
  async function walk(dir) {
    const entries = await fs.readdir(dir, { withFileTypes: true });
    const pngs = entries.filter(e => e.isFile() && /^frame_\d+\.png$/i.test(e.name));
    if (pngs.length) {
      found.push(dir);
      return;
    }
    for (const entry of entries) if (entry.isDirectory()) await walk(path.join(dir, entry.name));
  }
  await walk(root);
  return found;
}

async function encodeSequences(sequencesDir, outputDir) {
  const script = path.join(pluginRoot, "scripts", "encode-alpha.swift");
  assert(await exists(script), "Missing bundled encoder: " + script);
  const swift = whichSync("swift") || "/usr/bin/swift";
  await fs.mkdir(outputDir, { recursive: true });
  const { stdout, stderr } = await runProcess(swift, ["-O", script, sequencesDir, "--output-dir", outputDir, "--overwrite"], 30 * 60 * 1000);
  return { stdout: stdout.trim(), stderr: stderr.trim() };
}

function wallpaperMetadata(slug, name, placement) {
  const states = ["waking", "idle", "listening", "thinking", "searching", "loading", "working", "writing", "celebrate"];
  const pack = {
    id: slug,
    name: name || slug,
    version: "1.0.0",
    resolution: [2560, 1440],
    aspectRatio: "16:9",
    nativeFps: 24,
    supportedFpsOptions: [24, 30, 60, 120],
    stateMachine: "STATE_MACHINE.json",
    defaultState: "idle",
    states,
    layeredWindowSkySupported: true,
    weatherEffectsSupported: true
  };
  if (placement) pack.layered = { placement };
  const definitions = {};
  for (const state of states) {
    definitions[state] = {
      file: "clips/" + state + ".mp4",
      grokbot_state: state,
      loopable: state !== "waking" && state !== "celebrate",
      transitions_to: ["idle"]
    };
  }
  const machine = {
    name: name || slug,
    version: "1.0.0",
    aspect_ratio: "16:9",
    resolution: [2560, 1440],
    fps: 24,
    states: definitions,
    default_flow: ["idle"]
  };
  return { pack, machine };
}

async function installDirectory(source, destination, force) {
  const present = await exists(destination);
  assert(!present || force, "Refusing to overwrite existing pack: " + destination + ". Pass force=true to replace it.");
  await fs.mkdir(path.dirname(destination), { recursive: true });
  const temp = await fs.mkdtemp(path.join(path.dirname(destination), ".plugin-install-"));
  const staged = path.join(temp, "pack");
  const backup = path.join(temp, "backup");
  try {
    await fs.cp(source, staged, { recursive: true });
    if (present) await fs.rename(destination, backup);
    try {
      await fs.rename(staged, destination);
    } catch (e) {
      if (present) await fs.rename(backup, destination);
      throw e;
    }
  } finally {
    await fs.rm(temp, { recursive: true, force: true });
  }
}

async function encodeAndInstallPack(args) {
  assert(SLUG.test(args.slug), "Invalid slug.");
  const kind = args.kind;
  const force = args.force === true;
  if (BUILTIN_SLUGS.has(args.slug) && !force) {
    throw new Error("Refusing to overwrite built-in pack '" + args.slug + "'. Choose another slug, or pass force=true.");
  }
  const sequences = expand(args.sequences_dir);
  assert(await exists(sequences), "sequences_dir does not exist: " + sequences);
  const found = await sequenceDirs(sequences);
  assert(found.length > 0, "No frame_*.png sequences found under " + sequences);

  const staging = await fs.mkdtemp(path.join(os.tmpdir(), "grok-wallpaper-pack-"));
  try {
    if (kind === "desktop_pet") {
      const encoded = await encodeSequences(sequences, staging);
      for (const clip of PET_CLIPS) {
        assert(await exists(path.join(staging, clip + ".mov")), "Desktop pet pack is missing " + clip + ".mov after encoding.");
      }
      await fs.writeFile(path.join(staging, "pack.json"), JSON.stringify({
        id: args.slug,
        name: args.name || args.slug,
        type: "desktop_pet",
        version: "1.0.0"
      }, null, 2));
      const calibration = await calibrateWalk(staging, args);
      const destination = path.join(petRoot(), args.slug);
      const validation = await validatePet(staging);
      await installDirectory(staging, destination, force);
      const result = {
        ok: true,
        kind,
        slug: args.slug,
        path: destination,
        encoded: encoded.stdout,
        validation,
        calibration,
        activated: false
      };
      if (args.activate !== false) {
        try {
          result.app = await request("POST", "/pet", { pack: args.slug, enabled: true });
          result.activated = true;
        } catch (e) {
          result.ok = false;
          result.error = "Pet pack was installed but could not be activated: " + e.message;
        }
      }
      return result;
    }

    const layered = path.join(staging, "layered");
    await fs.mkdir(layered, { recursive: true });
    const encoded = await encodeSequences(sequences, layered);
    for (const clip of DESK_CLIPS) {
      assert(await exists(path.join(layered, clip + ".mov")), "Wallpaper pack is missing layered/" + clip + ".mov after encoding.");
    }
    const base = args.base_pack ? expand(args.base_pack) : await findDefaultPack();
    assert(base, "No default room pack found. Pass base_pack with a pack that contains layered/room_clean_2k.jpg.");
    for (const file of ["room_clean_2k.jpg", "window_glass_mask_layered.png", "layered_lights_on_add.png", "layered_lights_off_mul.png"]) {
      const custom = args.room_dir ? path.join(expand(args.room_dir), file) : null;
      const fromCustom = custom && await exists(custom);
      const copied = fromCustom
        ? await copyIfPresent(custom, path.join(layered, file))
        : await copyIfPresent(path.join(base, "layered", file), path.join(layered, file));
      assert(copied, "Missing room asset: " + file);
    }
    if (args.room_dir && await exists(path.join(expand(args.room_dir), "skies"))) {
      await copyIfPresent(path.join(expand(args.room_dir), "skies"), path.join(staging, "skies"));
    } else {
      await copyIfPresent(path.join(base, "skies"), path.join(staging, "skies"));
    }
    await copyIfPresent(path.join(base, "layered", "audio"), path.join(layered, "audio"));
    if (args.placement !== undefined) {
      assert(isObject(args.placement), "placement must be an object.");
      validatePlacement({ placement: args.placement });
    }
    const meta = wallpaperMetadata(args.slug, args.name, args.placement);
    await fs.writeFile(path.join(staging, "pack.json"), JSON.stringify(meta.pack, null, 2));
    await fs.writeFile(path.join(staging, "STATE_MACHINE.json"), JSON.stringify(meta.machine, null, 2));
    const validation = await validatePack(staging);
    const destination = path.join(installedRoot(), args.slug);
    await installDirectory(staging, destination, force);
    const result = {
      ok: true,
      kind: "wallpaper",
      slug: args.slug,
      path: destination,
      encoded: encoded.stdout,
      validation: { ok: true, valid: true, warnings: validation.warnings },
      activated: false
    };
    if (args.activate !== false) {
      try {
        result.app = await request("POST", "/packs/activate", { slug: args.slug, path: destination });
        result.activated = true;
      } catch (e) {
        result.ok = false;
        result.error = "Wallpaper pack was installed but could not be activated: " + e.message;
      }
    }
    return result;
  } finally {
    await fs.rm(staging, { recursive: true, force: true });
  }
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
      pack_dir: { type: "string", minLength: 1, description: "Directory containing pack.json, STATE_MACHINE.json, and layered/ or clips/ on the Mac." },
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
  },
  {
    name: "get_status",
    description: "Read the current wallpaper, character animation, and environment status.",
    inputSchema: schema({}),
    annotations: { readOnlyHint: true },
    run: () => request("GET", "/status")
  },
  {
    name: "control_pet",
    description: "Read desktop pet status when called with no arguments, or change its visibility, size, movement, mouse interaction, or pose. click and poke trigger a random action, including crouching.",
    inputSchema: schema({
      pack: { type: "string", minLength: 1, description: "Switch to a slug listed by GET /pet." },
      enabled: { type: "boolean", description: "Show or hide the desktop pet." },
      size: { type: "string", enum: ["small", "medium", "large", "xl"], description: "small=220, medium=300, large=380, xl=460 points wide." },
      width: { type: "number", enum: [220, 300, 380, 460], description: "Width in points. The app supports these four preset widths. Use either width or size." },
      movementMode: { type: "string", enum: ["stay", "follow", "roam"], description: "stay: remain in place; follow: follow the mouse; roam: walk around." },
      clickThrough: { type: "boolean", description: "Let mouse events pass through the pet." },
      click: { type: "boolean", description: "Trigger a random click action." },
      poke: { type: "boolean", description: "Alias for clicking the pet." },
      state: { type: "string", enum: ["idle", "walk_cycle", "crouch", "thinking", "working", "speaking", "celebrating", "auto"], description: "Manual pose; auto restores automatic responses." },
      direction: { type: "string", enum: ["left", "right"] },
      resetPosition: { type: "boolean" }
    }),
    run: args => {
      if (!Object.keys(args).length) return request("GET", "/pet");
      const body = { ...args };
      if (body.width !== undefined) {
        assert(body.size === undefined, "Use either size or width, not both.");
        body.size = ({ 220: "small", 300: "medium", 380: "large", 460: "xl" })[body.width];
        delete body.width;
      }
      return request("POST", "/pet", body);
    }
  },
  {
    name: "set_mode",
    description: "Switch the wallpaper between layered transparent character rendering and classic full-frame videos.",
    inputSchema: schema({ mode: { type: "string", enum: ["layered", "classic"] } }, ["mode"]),
    run: args => request("POST", "/mode", { layered: args.mode === "layered" })
  },
  {
    name: "set_wallpaper_enabled",
    description: "Enable or disable the live wallpaper independently of the desktop pet. Requires an app build supporting /wallpaper.",
    inputSchema: schema({ enabled: { type: "boolean" } }, ["enabled"]),
    run: args => request("POST", "/wallpaper", { enabled: args.enabled })
  },
  {
    name: "set_audio_enabled",
    description: "Enable or disable layered character action sounds (typing and cheering). Background music is controlled separately. Requires an app build supporting /audio.",
    inputSchema: schema({ enabled: { type: "boolean" } }, ["enabled"]),
    run: args => request("POST", "/audio", { enabled: args.enabled })
  },
  {
    name: "wallpaper_validate_pack",
    description: "Validate a local wallpaper pack or desktop pet pack without installing or activating it.",
    inputSchema: schema({
      pack_dir: { type: "string", minLength: 1 },
      type: { type: "string", enum: ["wallpaper", "desktop_pet"], description: "Defaults to wallpaper." }
    }, ["pack_dir"]),
    annotations: { readOnlyHint: true },
    run: async args => {
      if (args.type === "desktop_pet") return validatePet(args.pack_dir);
      const { root, pack, warnings } = await validatePack(args.pack_dir);
      return { ok: true, valid: true, type: "wallpaper", path: root, id: pack.id, name: pack.name, warnings };
    }
    },
  {
    name: "matte_chroma_video",
    description: "Matte a green-screen video into transparent PNG frames with pure chroma key and neutral despill. mode=loop builds a 1:1 seamless ping-pong loop, mode=three-part splits enter/loop/exit at enter_frame, mode=oneshot keeps the original order. Returns a frame-by-frame alpha audit: green spill, magenta halo, corner alpha, and seam difference.",
    inputSchema: schema({
      input: { type: "string", minLength: 1, description: "Green-screen .mp4 or .mov, or a directory of PNG frames." },
      output_dir: { type: "string", minLength: 1, description: "Directory for the transparent PNG sequence." },
      mode: { type: "string", enum: ["loop", "three-part", "oneshot"], description: "Defaults to loop." },
      enter_frame: { type: "number", description: "Source frame where the sustained pose begins. Used by three-part." },
      peak_frame: { type: "number", description: "Optional ping-pong turnaround frame for loop mode." },
      loop_style: { type: "string", enum: ["pingpong", "forward", "auto"] },
      clip_name: { type: "string", description: "For three-part, write <clip_name>_enter, <clip_name>_loop and <clip_name>_exit." },
      wall_clean: { type: "boolean", description: "Remove a generated green wall panel connected to the frame border." },
      qa_sheet: { type: "string", description: "Optional PNG contact sheet path." },
      resize: { type: "string", description: "Optional output size such as 720x1280." }
    }, ["input", "output_dir"]),
    run: args => matteChromaVideo(args)
  },
  {
    name: "encode_and_install_pack",
    description: "Encode transparent PNG sequences into HEVC-with-Alpha .mov files, write pack metadata, validate the pack, install it into ~/Library/Application Support/AgentLiveWallpaper/{packs,pet-packs}/<slug>/, and optionally hot-activate it. Built-in packs office_2k_v1 and desktop_pet_v1 are not overwritten unless force=true.",
    inputSchema: schema({
      kind: { type: "string", enum: ["wallpaper", "desktop_pet"] },
      slug: { type: "string", pattern: "^[a-z0-9][a-z0-9_-]{0,63}$" },
      sequences_dir: { type: "string", minLength: 1, description: "Directory whose subfolders contain frame_0000.png sequences named after the clips." },
      name: { type: "string", description: "Display name stored in pack.json." },
      placement: { type: "object", description: "Optional layered placement {x, y, scale} for a wallpaper pack." },
      room_dir: { type: "string", description: "Optional directory containing custom room_clean_2k.jpg and related layered room files." },
      base_pack: { type: "string", description: "Pack used to copy the default room, masks, lights and skies. Defaults to office_2k_v1." },
      activate: { type: "boolean", description: "Hot-activate after install. Defaults to true." },
      force: { type: "boolean", description: "Allow replacing an existing pack, including a built-in slug." },
      walk_style: { type: "string", enum: ["stride", "glide", "hop"], description: "Desktop pet walk style written to pet.json. Defaults to stride." },
      walk_facing: { type: "string", enum: ["auto", "right", "left"], description: "Native facing of walk_cycle. Defaults to auto detection." }
    }, ["kind", "slug", "sequences_dir"]),
    run: args => encodeAndInstallPack(args)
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
