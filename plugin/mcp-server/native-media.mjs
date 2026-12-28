import fs from "node:fs/promises";
import path from "node:path";
import os from "node:os";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const exec = promisify(execFile);
const source = fileURLToPath(new URL("./validate-media.swift", import.meta.url));
let compiled;

async function compiler() {
  if (!compiled) {
    compiled = (async () => {
      const content = await fs.readFile(source);
      const hash = crypto.createHash("sha256").update(content).digest("hex").slice(0, 20);
      const cache = path.join(os.userInfo().homedir, "Library", "Caches", "AgentLiveWallpaper");
      await fs.mkdir(cache, { recursive: true, mode: 0o700 });
      const binary = path.join(cache, "validate-media-" + hash);
      try {
        await fs.access(binary, fs.constants.X_OK);
        return binary;
      } catch {}
      const temp = await fs.mkdtemp(path.join(cache, ".compile-"));
      try {
        const output = path.join(temp, "validate-media");
        await exec("/usr/bin/xcrun", ["swiftc", "-O", "-suppress-warnings", source, "-o", output], {
          timeout: 120000, maxBuffer: 4 * 1024 * 1024
        });
        await fs.rename(output, binary);
        return binary;
      } finally {
        await fs.rm(temp, { recursive: true, force: true });
      }
    })().catch(e => {
      compiled = undefined;
      throw new Error("Cannot build the native macOS media validator. Install Xcode Command Line Tools. " + (e.stderr || e.message));
    });
  }
  return compiled;
}

export async function validateNative(items) {
  if (!items.length) return [];
  const binary = await compiler();
  const temp = await fs.mkdtemp(path.join(os.tmpdir(), "wallpaper-validate-"));
  try {
    const manifest = path.join(temp, "media.json");
    await fs.writeFile(manifest, JSON.stringify(items.map(({ path, kind }) => ({ path, kind }))));
    const { stdout } = await exec(binary, [manifest], { timeout: 180000, maxBuffer: 4 * 1024 * 1024 });
    const results = JSON.parse(stdout);
    for (let i = 0; i < items.length; i++) {
      const item = items[i], result = results[i];
      if (!result || !result.ok) throw new Error("Invalid media " + item.relative + ": " + (result?.error || "missing validation result"));
      if (item.resolution && (result.width !== item.resolution[0] || result.height !== item.resolution[1])) {
        throw new Error(item.relative + " resolution is " + result.width + "x" + result.height +
          "; expected " + item.resolution.join("x") + ".");
      }
    }
    return results;
  } finally {
    await fs.rm(temp, { recursive: true, force: true });
  }
}
