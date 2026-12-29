#!/usr/bin/env python3
"""Calibrate a desktop pet's per-character walk profile and write <pack>/pet.json.

Usage:
  calibrate-walk.py <pack-dir | walk_cycle.mov | png-sequence-dir>
                    [--style stride|glide|hop] [--facing auto|right|left]
                    [--output pet.json] [--keep-anchors]

Measures the walk_cycle clip frame by frame:
  * lower 35% (legs/feet) motion energy -> standing / turnaround frames get 0
  * horizontal shift of the planted foot -> stride speed and native facing
The result drives DesktopPetController's per-character walking algorithm.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter1d

HERE = os.path.dirname(os.path.abspath(__file__))

ALPHA_DECODER = r'''
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
guard let track = asset.tracks(withMediaType: .video).first else { exit(2) }
let reader = try! AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(out)
reader.startReading()
var index = 0
var sawAlpha = false
while let sample = out.copyNextSampleBuffer() {
    guard let px = CMSampleBufferGetImageBuffer(sample) else { continue }
    CVPixelBufferLockBaseAddress(px, .readOnly)
    let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), row = CVPixelBufferGetBytesPerRow(px)
    let base = CVPixelBufferGetBaseAddress(px)!
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
        for x in 0..<w {
            let s = x * 4, d = (y * w + x) * 4
            let a = line[s + 3]
            if a < 250 { sawAlpha = true }
            // Un-premultiply so dark clothing stays visible.
            if a > 0 {
                rgba[d] = UInt8(min(255, Int(line[s + 2]) * 255 / Int(a)))
                rgba[d + 1] = UInt8(min(255, Int(line[s + 1]) * 255 / Int(a)))
                rgba[d + 2] = UInt8(min(255, Int(line[s]) * 255 / Int(a)))
            }
            rgba[d + 3] = a
        }
    }
    CVPixelBufferUnlockBaseAddress(px, .readOnly)
    let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
        provider: CGDataProvider(data: Data(rgba) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
    let url = URL(fileURLWithPath: args[2]).appendingPathComponent(String(format: "frame_%04d.png", index))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    index += 1
}
let fps = track.nominalFrameRate
print("{\"frames\":\(index),\"fps\":\(fps),\"alpha\":\(sawAlpha)}")
'''


def fail(msg):
    print(json.dumps({"ok": False, "error": msg}))
    sys.exit(1)


def decode_movie(movie, out_dir):
    src = os.path.join(tempfile.mkdtemp(prefix="calwalk-swift-"), "decode.swift")
    with open(src, "w") as f:
        f.write(ALPHA_DECODER)
    swift = shutil.which("swift") or "/usr/bin/swift"
    proc = subprocess.run([swift, src, movie, out_dir], capture_output=True, text=True, timeout=900)
    shutil.rmtree(os.path.dirname(src), ignore_errors=True)
    if proc.returncode != 0:
        fail("decode failed: " + (proc.stderr or proc.stdout)[-600:])
    info = json.loads(proc.stdout.strip().splitlines()[-1])
    return info


def load_masks(png_dir):
    files = sorted(f for f in os.listdir(png_dir) if f.lower().endswith(".png"))
    if not files:
        fail("no PNG frames in " + png_dir)
    masks, colors = [], []
    for name in files:
        im = np.asarray(Image.open(os.path.join(png_dir, name)).convert("RGBA")).astype(np.int16)
        colors.append(im)
        masks.append(im[..., 3] > 40)
    if not any(m.mean() < 0.98 for m in masks):
        # No alpha channel: treat near-black background as transparent.
        masks = [c[..., :3].sum(axis=2) > 30 for c in colors]
    return masks


def best_shift(a, b, limit=40):
    best = None
    for s in range(-limit, limit + 1):
        d = np.abs(a - np.roll(b, -s, axis=1)).sum()
        if best is None or d < best[0]:
            best = (d, s)
    return best[1]


def calibrate(masks, fps):
    n = len(masks)
    H, W = masks[0].shape
    boxes = []
    for m in masks:
        ys, xs = np.nonzero(m)
        if len(ys) == 0:
            boxes.append(None)
        else:
            boxes.append((ys.min(), ys.max(), xs.min(), xs.max()))
    valid = [b for b in boxes if b]
    if not valid:
        fail("walk_cycle frames are empty")
    char_h = float(np.median([b[1] - b[0] + 1 for b in valid]))

    energy = np.zeros(n)
    shifts = np.zeros(n)
    for i in range(n):
        j = (i + 1) % n  # loop seam included
        a, b = masks[i], masks[j]
        box = boxes[j] or boxes[i]
        if box is None:
            continue
        top, bot = box[0], box[1]
        y0 = int(bot - 0.35 * (bot - top + 1))
        la, lb = a[y0:bot + 1], b[y0:bot + 1]
        energy[j] = np.logical_xor(la, lb).sum() / max(1.0, char_h)
        y1 = int(bot - 0.30 * (bot - top + 1))
        shifts[j] = best_shift(a[y1:bot + 1].astype(float), b[y1:bot + 1].astype(float))
    # energy[j] is motion from j-1 -> j; frame j's speed uses motion arriving at j and leaving j.
    energy = np.maximum(energy, np.roll(energy, -1))

    hi = float(np.percentile(energy, 85))
    floor = max(0.6, 0.10 * hi)
    active = energy > floor
    # Drop isolated single-frame blips and fill single-frame holes.
    if n >= 3:
        act = active.copy()
        for i in range(n):
            p, q = active[(i - 1) % n], active[(i + 1) % n]
            if active[i] and not p and not q:
                act[i] = False
            if not active[i] and p and q:
                act[i] = True
        active = act

    weights = np.zeros(n)
    if active.any():
        raw = np.where(active, energy, 0.0)
        sm = gaussian_filter1d(raw, sigma=2.0, mode="wrap")
        sm = np.where(active, sm, 0.0)
        mean_active = sm[active].mean()
        if mean_active > 0:
            weights = np.clip(sm / mean_active, 0.0, 1.5)
        weights[~active] = 0.0
    else:
        weights[:] = 1.0
        active[:] = True

    # Planted foot slides backward in the source; its speed is the ground speed.
    step = np.abs(shifts[active & (np.abs(shifts) >= 1)])
    stride_px = float(np.median(step)) if step.size else 0.0
    if stride_px <= 0:
        speed_ratio = 0.24 * char_h / H
    else:
        speed_ratio = stride_px * fps / H
    speed_ratio = float(np.clip(speed_ratio, 0.04, 0.8))

    # Facing: while walking in place the planted foot travels opposite the facing.
    moving = shifts[active & (np.abs(shifts) >= 2)]
    if moving.size:
        facing = "right" if np.median(moving) < 0 else "left"
        # Use the sign that dominates by magnitude to resist swing-leg outliers.
        neg = -moving[moving < 0].sum()
        pos = moving[moving > 0].sum()
        facing = "right" if neg >= pos else "left"
    else:
        facing = "right"
    return weights, speed_ratio, facing, active, char_h, H, stride_px


STYLE_BOB = {"stride": (0.0, 0.0), "glide": (0.012, 0.8), "hop": (0.018, 2.0)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("--style", choices=["stride", "glide", "hop"], default=None)
    ap.add_argument("--facing", choices=["auto", "right", "left"], default="auto")
    ap.add_argument("--output", default=None)
    ap.add_argument("--fps", type=float, default=None)
    args = ap.parse_args()

    src = os.path.abspath(os.path.expanduser(args.input))
    tmp = None
    fps = args.fps or 24.0
    if os.path.isdir(src) and os.path.exists(os.path.join(src, "walk_cycle.mov")):
        pack = src
        movie = os.path.join(src, "walk_cycle.mov")
    elif os.path.isdir(src):
        pack = os.path.dirname(src.rstrip("/")) if os.path.basename(src.rstrip("/")) != "" else src
        movie = None
        png_dir = src
    elif os.path.isfile(src):
        pack = os.path.dirname(src)
        movie = src
    else:
        fail("input not found: " + src)

    if movie:
        tmp = tempfile.mkdtemp(prefix="calwalk-")
        info = decode_movie(movie, tmp)
        png_dir = tmp
        if not args.fps and info.get("fps"):
            fps = float(info["fps"])
    try:
        masks = load_masks(png_dir)
        weights, speed_ratio, facing, active, char_h, H, stride_px = calibrate(masks, fps)
    finally:
        if tmp:
            shutil.rmtree(tmp, ignore_errors=True)

    out = args.output or os.path.join(pack, "pet.json")
    existing = {}
    if os.path.exists(out):
        try:
            with open(out) as f:
                existing = json.load(f)
        except Exception:
            existing = {}
    style = args.style or (existing.get("walk") or {}).get("style") or "stride"
    if args.facing != "auto":
        facing = args.facing
    bob_amp, bob_hz = STYLE_BOB[style]
    slug = os.path.basename(pack.rstrip("/"))
    name = existing.get("name")
    if not name and os.path.exists(os.path.join(pack, "pack.json")):
        try:
            name = json.load(open(os.path.join(pack, "pack.json"))).get("name")
        except Exception:
            name = None
    pet = dict(existing)
    pet["id"] = existing.get("id") or slug
    pet["name"] = name or slug
    pet["walk"] = {
        "style": style,
        "facing": facing,
        "speedRatio": round(speed_ratio, 4),
        "minSpeedFactor": 0.0,
        "bobAmplitude": bob_amp,
        "bobHz": bob_hz,
        "frameSpeeds": [round(float(w), 3) for w in weights],
    }
    with open(out, "w") as f:
        json.dump(pet, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(json.dumps({
        "ok": True, "petJson": out, "style": style, "facing": facing,
        "speedRatio": round(speed_ratio, 4), "stridePxPerFrame": round(stride_px, 2),
        "fps": round(fps, 3), "frames": len(weights),
        "activeFramePct": round(100.0 * float(active.mean()), 1),
        "charHeightRatio": round(char_h / H, 4),
        "bobAmplitude": bob_amp, "bobHz": bob_hz,
    }))


if __name__ == "__main__":
    main()

