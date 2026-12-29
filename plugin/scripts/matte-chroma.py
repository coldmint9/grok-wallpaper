#!/usr/bin/env python3
"""Pure chroma-key matte for green-screen character videos.

Physics-based key:
  lo = 42
  hi = max(135, bg_ge * 0.72)
Neutral despill only lowers channels. It never boosts red or blue,
never runs a segmentation model, and never divides the full RGB
by alpha as (rgb - (1 - a) * bg) / a.

Modes:
  loop        1:1 ping-pong seamless loop (one source frame per output frame)
  three-part  split into enter / loop / exit around --enter-frame
  oneshot     matte every frame in order, no loop reconstruction

Dependencies: python3, numpy, pillow. scipy is optional (wall cleanup).
Video decode uses ffmpeg when available, otherwise macOS AVFoundation.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

MISSING = []
try:
    import numpy as np
except ImportError:
    MISSING.append("numpy")
try:
    from PIL import Image, ImageDraw
except ImportError:
    MISSING.append("pillow")

HERE = Path(__file__).resolve().parent
PLUGIN_ROOT = HERE.parent


def die(message, code=2):
    print(json.dumps({"ok": False, "error": message}, ensure_ascii=False), file=sys.stderr)
    raise SystemExit(code)


def candidate_pythons():
    seen = []
    for path in (
        PLUGIN_ROOT / ".venv" / "bin" / "python",
        Path.home() / ".local" / "share" / "grok-wallpaper" / "venv" / "bin" / "python",
    ):
        if path.is_file() and os.access(path, os.X_OK):
            seen.append(str(path))
    return seen


def ensure_deps():
    if not MISSING:
        return
    if os.environ.get("GROK_WALLPAPER_MATTE_REEXEC") != "1":
        for python in candidate_pythons():
            if Path(python).resolve() == Path(sys.executable).resolve():
                continue
            env = os.environ.copy()
            env["GROK_WALLPAPER_MATTE_REEXEC"] = "1"
            os.execve(python, [python, str(Path(__file__).resolve()), *sys.argv[1:]], env)
    die(
        "Missing Python packages: "
        + ", ".join(MISSING)
        + ". Install them with: python3 -m pip install numpy pillow scipy"
        + " (or run plugin/install-plugin.sh, which creates plugin/.venv)."
    )


def find_ffmpeg():
    names = ["ffmpeg"]
    extras = [
        "/opt/homebrew/bin/ffmpeg",
        "/usr/local/bin/ffmpeg",
        str(Path.home() / "Library/Application Support/bilibili/ffmpeg/ffmpeg"),
    ]
    found = shutil.which("ffmpeg")
    if found:
        return found
    for path in extras:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None


def find_ffprobe(ffmpeg):
    found = shutil.which("ffprobe")
    if found:
        return found
    if ffmpeg:
        sibling = Path(ffmpeg).with_name("ffprobe")
        if sibling.is_file() and os.access(sibling, os.X_OK):
            return str(sibling)
    return None


def load_png_dir(directory: Path):
    files = sorted(directory.glob("frame_*.png")) or sorted(directory.glob("*.png"))
    if not files:
        die("No PNG frames in " + str(directory))
    frames = []
    for file in files:
        frames.append(np.asarray(Image.open(file).convert("RGB")))
    return frames


def decode_ffmpeg(path: Path, ffmpeg: str):
    probe = find_ffprobe(ffmpeg)
    if probe:
        raw_probe = subprocess.run(
            [probe, "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=p=0", str(path)],
            capture_output=True, text=True,
        )
        if raw_probe.returncode != 0:
            die("ffprobe failed: " + raw_probe.stderr.strip())
        parts = raw_probe.stdout.strip().split(",")
        width, height = int(parts[0]), int(parts[1])
    else:
        width = height = None
        info = subprocess.run([ffmpeg, "-i", str(path)], capture_output=True, text=True)
        import re
        match = re.search(r"Video:.*?(\d{2,5})x(\d{2,5})", info.stderr)
        if match:
            width, height = int(match.group(1)), int(match.group(2))
    decoded = subprocess.run(
        [ffmpeg, "-v", "error", "-i", str(path), "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        capture_output=True,
    )
    if decoded.returncode != 0:
        die("ffmpeg decode failed: " + decoded.stderr.decode("utf-8", "replace").strip())
    if width is None:
        if sys.platform == "darwin":
            return decode_avfoundation(path)
        die("Could not read video frame size. Install ffprobe, or use the macOS AVFoundation decoder.")
    buf = np.frombuffer(decoded.stdout, np.uint8)
    if buf.size % (width * height * 3) != 0:
        die("Decoded byte count does not match %dx%d." % (width, height))
    return list(buf.reshape(-1, height, width, 3))


def decode_avfoundation(path: Path):
    swift = shutil.which("swift") or "/usr/bin/swift"
    script = HERE / "decode-frames.swift"
    if not Path(swift).exists() or not script.is_file():
        die("Missing decoder. Install ffmpeg, or use macOS swift with plugin/scripts/decode-frames.swift.")
    tmp = Path(tempfile.mkdtemp(prefix="grok-wallpaper-decode-"))
    try:
        proc = subprocess.run(
            [swift, str(script), str(path), str(tmp)],
            capture_output=True, text=True,
        )
        if proc.returncode != 0:
            die("AVFoundation decode failed: " + (proc.stderr or proc.stdout).strip())
        return load_png_dir(tmp)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def load_frames(path: Path):
    if path.is_dir():
        return load_png_dir(path)
    if not path.is_file():
        die("Input not found: " + str(path))
    ffmpeg = find_ffmpeg()
    if ffmpeg:
        return decode_ffmpeg(path, ffmpeg)
    if sys.platform == "darwin":
        return decode_avfoundation(path)
    die("Missing dependency: ffmpeg. Install FFmpeg and make sure ffmpeg is on PATH.")


def estimate_bg(rgb):
    h, w, _ = rgb.shape
    p = max(16, min(40, w // 18))
    corners = np.concatenate([
        rgb[:p, :p].reshape(-1, 3),
        rgb[:p, -p:].reshape(-1, 3),
        rgb[-p:, :p].reshape(-1, 3),
        rgb[-p:, -p:].reshape(-1, 3),
    ], axis=0)
    return np.median(corners, axis=0).astype(np.float32)


def label_components(mask):
    try:
        from scipy import ndimage
        labeled, count = ndimage.label(mask)
        return labeled, count
    except ImportError:
        pass
    h, w = mask.shape
    labeled = np.zeros((h, w), np.int32)
    count = 0
    ys, xs = np.nonzero(mask)
    for y, x in zip(ys.tolist(), xs.tolist()):
        if labeled[y, x]:
            continue
        count += 1
        stack = [(y, x)]
        labeled[y, x] = count
        while stack:
            cy, cx = stack.pop()
            for ny, nx in ((cy - 1, cx), (cy + 1, cx), (cy, cx - 1), (cy, cx + 1)):
                if 0 <= ny < h and 0 <= nx < w and mask[ny, nx] and labeled[ny, nx] == 0:
                    labeled[ny, nx] = count
                    stack.append((ny, nx))
    return labeled, count


def wall_mask_from_source(f):
    bg = np.median(np.concatenate([f[:30, :30].reshape(-1, 3), f[-30:, :30].reshape(-1, 3)]), 0)
    top = np.median(f[0:40], axis=0)
    dist = np.linalg.norm(top - bg, axis=1)
    cols = np.where(dist > 22)[0]
    if len(cols) < 8:
        return None
    x0, x1 = int(cols.min()), int(cols.max())
    if x0 > f.shape[1] - 12:
        return None
    h, w, _ = f.shape
    mask = np.zeros((h, w), bool)
    for x in range(max(0, x0 - 2), min(w, x1 + 3)):
        d = np.linalg.norm(f[:, x] - top[x], axis=1)
        mask[:, x] = d < 38
    lab, _ = label_components(mask)
    top_labels = set(np.unique(lab[0:40, max(0, x0 - 2):min(w, x1 + 3)]).tolist())
    top_labels.discard(0)
    if not top_labels:
        return None
    return np.isin(lab, list(top_labels))


def dilate(mask, iterations):
    try:
        from scipy import ndimage
        return ndimage.binary_dilation(mask, iterations=iterations)
    except ImportError:
        out = mask.copy()
        for _ in range(iterations):
            nxt = out.copy()
            nxt[1:] |= out[:-1]
            nxt[:-1] |= out[1:]
            nxt[:, 1:] |= out[:, :-1]
            nxt[:, :-1] |= out[:, 1:]
            out = nxt
        return out


def erode(mask, iterations):
    return ~dilate(~mask, iterations)


def nearest_color(fg, interior):
    """Copy the nearest interior foreground RGB onto every pixel."""
    try:
        from scipy import ndimage
        _, inds = ndimage.distance_transform_edt(~interior, return_indices=True)
        return fg[inds[0], inds[1]]
    except ImportError:
        filled = fg.copy()
        known = interior.copy()
        for _ in range(8):
            if known.all():
                break
            for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                shifted_known = np.roll(known, shift=(dy, dx), axis=(0, 1))
                shifted_rgb = np.roll(filled, shift=(dy, dx), axis=(0, 1))
                take = (~known) & shifted_known
                filled[take] = shifted_rgb[take]
                known |= take
        return filled

def matte(rgb_u8, wall_clean=False):
    rgb = rgb_u8.astype(np.float32)
    bg = estimate_bg(rgb)
    bg_ge = max(40.0, float(bg[1] - max(bg[0], bg[2])))
    r, g, b = rgb[:, :, 0], rgb[:, :, 1], rgb[:, :, 2]
    max_rb = np.maximum(r, b)
    avg_rb = 0.5 * (r + b)
    g_excess = g - max_rb
    lo = 42.0
    hi = max(135.0, bg_ge * 0.72)
    alpha = np.clip(1.0 - (g_excess - lo) / (hi - lo), 0.0, 1.0)
    alpha[alpha < 0.02] = 0.0
    alpha[alpha > 0.985] = 1.0
    wall_px = 0
    if wall_clean:
        cand = g_excess > 90.0
        lab, _ = label_components(cand)
        border = set(np.unique(np.concatenate([lab[0], lab[-1], lab[:, 0], lab[:, -1]])).tolist())
        border.discard(0)
        wall = np.isin(lab, list(border)) if border else np.zeros_like(cand)
        wall_px += int((wall & (alpha > 0)).sum())
        alpha[wall] = 0.0
        wm = wall_mask_from_source(rgb)
        if wm is not None:
            alpha[wm] = 0.0
            wall_px += int(wm.sum())
        bg2 = np.median(np.concatenate([rgb[:30, :30].reshape(-1, 3), rgb[-30:, :30].reshape(-1, 3)]), 0)
        top2 = np.median(rgb[0:40], axis=0)
        dist2 = np.linalg.norm(top2 - bg2, axis=1)
        cols2 = np.where(dist2 > 22)[0]
        if len(cols2) >= 8 and int(cols2.min()) <= rgb.shape[1] - 12:
            x0 = max(0, int(cols2.min()) - 8)
            x1 = min(rgb.shape[1], int(cols2.max()) + 3)
            band = np.zeros(alpha.shape, bool)
            band[:, x0:x1] = True
            shadow = band & (alpha > 0) & (g_excess > 16.0)
            alpha[shadow] = 0.0
            wall_px += int(shadow.sum())
    alpha[alpha <= 16.0 / 255.0] = 0.0

    # Bright white/pastel edges blended with green can keep G clipped near 255
    # while ge = G - max(R, B) stays below lo=42, so the mint rim stays opaque.
    # Tighten the key only on the 4px boundary band, then choke the outer fringe.
    edge_band = dilate(alpha < (250.0 / 255.0), 4)
    lo_edge = 16.0
    tight = np.clip(1.0 - (g_excess - lo_edge) / (hi - lo_edge), 0.0, 1.0)
    alpha[edge_band] = np.minimum(alpha[edge_band], tight[edge_band])
    outer = dilate(alpha < 0.08, 2) & (alpha > 0.0) & (g_excess > 12.0)
    alpha[outer] = np.clip((alpha[outer] - 0.12) / 0.88, 0.0, 1.0)
    alpha[alpha < (4.0 / 255.0)] = 0.0

    fg = rgb.copy()
    edge_w = np.clip((0.98 - alpha) / 0.60, 0.0, 1.0)
    g_limit = (1.0 - 0.55 * edge_w) * max_rb + (0.55 * edge_w) * avg_rb
    fg[:, :, 1] = np.minimum(g, g_limit)

    edge = (alpha > 0.02) & (alpha < 0.98)
    if np.any(edge):
        a_e = alpha[edge][:, None]
        rb_sub = np.stack([bg[0], 0.0, bg[2]])[None, :]
        # Only used as an upper bound, so red and blue can fall but never rise.
        unmix_rb = np.clip((fg[edge] - (1.0 - a_e) * rb_sub) / np.maximum(a_e, 0.55), 0.0, 255.0)
        fg[edge, 0] = np.minimum(fg[edge, 0], unmix_rb[:, 0])
        fg[edge, 2] = np.minimum(fg[edge, 2], unmix_rb[:, 2])
        fg[edge, 1] = np.minimum(fg[edge, 1], np.maximum(fg[edge, 0], fg[edge, 2]))
    # Strict neutral despill on partial alpha and the 5px boundary band.
    # Only lowers G. Never boosts R or B.
    band5 = dilate(alpha < (250.0 / 255.0), 5)
    target = (alpha < 1.0) | band5
    fg_max_rb = np.maximum(fg[:, :, 0], fg[:, :, 2])
    fg_avg_rb = 0.5 * (fg[:, :, 0] + fg[:, :, 2])
    near_neutral = np.abs(fg[:, :, 0] - fg[:, :, 2]) < 25.0
    g_cap = np.where(near_neutral, np.minimum(fg[:, :, 1], fg_avg_rb), np.minimum(fg[:, :, 1], fg_max_rb))
    fg[:, :, 1] = np.where(target, np.minimum(fg[:, :, 1], g_cap), fg[:, :, 1])

    # Despill alone leaves an olive/yellow rim when the green mix also pulled
    # blue down (G ~= R > B). Replace contaminated boundary color with the
    # nearest clean interior foreground color.
    interior = erode(alpha > 0.98, 3) & (g_excess < 8.0)
    if np.any(interior):
        edge_fix = (alpha > 0.0) & (~interior) & dilate(alpha < 0.98, 5) & (g_excess > 10.0)
        if np.any(edge_fix):
            filled = nearest_color(fg, interior)
            fg[edge_fix] = filled[edge_fix]

    fg[alpha == 0.0] = 0.0

    rgba = np.empty((rgb_u8.shape[0], rgb_u8.shape[1], 4), dtype=np.uint8)
    rgba[:, :, :3] = np.clip(np.rint(fg), 0, 255).astype(np.uint8)
    rgba[:, :, 3] = np.clip(np.rint(alpha * 255.0), 0, 255).astype(np.uint8)
    return rgba, wall_px, bg


def motion(frames):
    diffs = [0.0]
    prev = frames[0].astype(np.float32)
    for frame in frames[1:]:
        cur = frame.astype(np.float32)
        diffs.append(float(np.mean(np.abs(cur - prev))))
        prev = cur
    return np.asarray(diffs)


def choose_peak(diffs, lo):
    n = len(diffs)
    still = np.zeros(n)
    for i in range(n):
        nxt = diffs[i + 1] if i + 1 < n else diffs[i]
        still[i] = (diffs[i] + nxt) / 2.0
    kernel = np.ones(5) / 5.0
    smooth = np.convolve(still, kernel, mode="same")
    lo = max(1, min(lo, n - 1))
    peak = lo + int(np.argmin(smooth[lo:]))
    return peak


def pingpong(frames):
    if len(frames) < 3:
        return list(frames)
    return list(frames) + list(frames[-2:0:-1])


def composite(rgba, bg=128.0):
    x = rgba.astype(np.float32)
    a = x[:, :, 3:4] / 255.0
    return x[:, :, :3] * a + bg * (1.0 - a)


def seam_diff(a, b):
    return float(np.mean(np.abs(composite(a) - composite(b))))


def audit_frames(frames):
    green = 0
    magenta = 0
    corner = 0
    fringe = 0
    olive = 0
    fg_pct = []
    for rgba in frames:
        h, w = rgba.shape[:2]
        alpha = rgba[:, :, 3]
        r = rgba[:, :, 0].astype(np.int16)
        g = rgba[:, :, 1].astype(np.int16)
        b = rgba[:, :, 2].astype(np.int16)
        fg = alpha > 20
        green += int(np.sum(fg & ((g - np.maximum(r, b)) > 12)))
        partial = (alpha > 8) & (alpha < 250)
        magenta += int(np.sum(partial & (r > g + 18) & (b > g + 18)))
        p = max(4, min(24, w // 20, h // 20))
        corners = np.concatenate([
            alpha[:p, :p].ravel(), alpha[:p, -p:].ravel(),
            alpha[-p:, :p].ravel(), alpha[-p:, -p:].ravel(),
        ])
        corner = max(corner, int(corners.max()) if corners.size else 0)
        band = dilate(alpha < 250, 5) & (alpha >= 16)
        ge = g - np.maximum(r, b)
        fringe += int(np.sum(band & (ge > 6)))
        olive += int(np.sum(band & (b < np.minimum(r, g) - 18) & (g > b + 18)))
        fg_pct.append(100.0 * float(fg.mean()))
    seam = seam_diff(frames[-1], frames[0]) if len(frames) > 1 else 0.0
    return {
        "frames": len(frames),
        "width": int(frames[0].shape[1]),
        "height": int(frames[0].shape[0]),
        "green_spill_pixels": green,
        "magenta_pixels": magenta,
        "corner_alpha_max": corner,
        "edge_green_fringe_pixels": fringe,
        "edge_olive_fringe_pixels": olive,
        "seam_diff": round(seam, 4),
        "mean_fg_occupancy_pct": round(float(np.mean(fg_pct)), 2),
    }


def save_sequence(frames, directory: Path):
    if directory.exists():
        shutil.rmtree(directory)
    directory.mkdir(parents=True)
    for i, frame in enumerate(frames):
        Image.fromarray(frame, "RGBA").save(directory / ("frame_%04d.png" % i), compress_level=1)
    return str(directory)


def qa_sheet(groups, path: Path):
    tile_w, tile_h = 180, 320
    cols = 3
    rows = len(groups)
    sheet = Image.new("RGB", (tile_w * cols, tile_h * rows), (32, 34, 38))
    draw = ImageDraw.Draw(sheet)
    backgrounds = [(128, 128, 128), (255, 255, 255), (0, 0, 0)]
    labels = ["gray", "white", "black"]
    for row, (name, frames) in enumerate(groups):
        picks = [0, len(frames) // 2, len(frames) - 1]
        for col, bg in enumerate(backgrounds):
            idx = picks[min(col, len(picks) - 1)]
            comp = composite(frames[idx], bg=np.array(bg, dtype=np.float32))
            im = Image.fromarray(np.clip(comp, 0, 255).astype(np.uint8)).resize((tile_w, tile_h), Image.Resampling.LANCZOS)
            sheet.paste(im, (col * tile_w, row * tile_h))
            draw.rectangle([col * tile_w, row * tile_h, col * tile_w + tile_w, row * tile_h + 16], fill=(0, 0, 0))
            draw.text((col * tile_w + 4, row * tile_h + 2), "%s %s f%d" % (name, labels[col], idx), fill=(255, 255, 255))
    path.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(path)


def parse_args():
    parser = argparse.ArgumentParser(description="Pure chroma-key matte for green-screen character videos.")
    parser.add_argument("--input", required=True, help="Green-screen .mp4/.mov, or a directory of PNG frames.")
    parser.add_argument("--output-dir", required=True, help="Directory that receives transparent PNG sequences.")
    parser.add_argument("--mode", choices=["loop", "three-part", "oneshot"], default="loop")
    parser.add_argument("--enter-frame", type=int, default=None, help="Source frame where the sustained pose begins (three-part).")
    parser.add_argument("--loop-style", choices=["pingpong", "forward", "auto"], default="pingpong",
                        help="loop mode only. pingpong is the 1:1 seamless loop. auto keeps forward order when the ends already match.")
    parser.add_argument("--peak-frame", type=int, default=None, help="Optional ping-pong turnaround frame.")
    parser.add_argument("--clip-name", default=None, help="Prefix for three-part folders: <name>_enter, <name>_loop, <name>_exit.")
    parser.add_argument("--wall-clean", action="store_true", help="Remove a generated green wall panel connected to the border.")
    parser.add_argument("--qa-sheet", default=None, help="Optional PNG contact sheet path.")
    parser.add_argument("--resize", default=None, help="Optional WxH, for example 720x1280.")
    return parser.parse_args()


def maybe_resize(frames, spec):
    if not spec:
        return frames
    try:
        w, h = [int(x) for x in spec.lower().split("x")]
    except Exception:
        die("--resize must look like 720x1280")
    out = []
    for frame in frames:
        if frame.shape[1] == w and frame.shape[0] == h:
            out.append(frame)
        else:
            out.append(np.asarray(Image.fromarray(frame, "RGBA").resize((w, h), Image.Resampling.LANCZOS)))
    return out


def main():
    args = parse_args()
    ensure_deps()
    source = Path(args.input).expanduser()
    output = Path(args.output_dir).expanduser()
    raw = load_frames(source)
    if len(raw) < 2:
        die("Need at least 2 frames, got %d." % len(raw))

    mattes = []
    wall_px = 0
    bgs = []
    for frame in raw:
        rgba, removed, bg = matte(frame, args.wall_clean)
        mattes.append(rgba)
        wall_px += removed
        bgs.append(bg)
    mattes = maybe_resize(mattes, args.resize)

    report = {
        "ok": True,
        "mode": args.mode,
        "input": str(source),
        "raw_frames": len(raw),
        "wall_pixels_removed": wall_px,
        "bg": [round(float(x), 2) for x in np.median(np.stack(bgs), 0)],
        "key": {"lo": 42, "hi_rule": "max(135, bg_ge*0.72)"},
    }
    groups = []

    if args.mode == "oneshot":
        dest = output
        save_sequence(mattes, dest)
        audit = audit_frames(mattes)
        report.update(audit)
        report["output"] = str(dest)
        groups.append(("oneshot", mattes))
    elif args.mode == "loop":
        style = args.loop_style
        forward_seam = seam_diff(mattes[-1], mattes[0])
        if style == "auto":
            style = "forward" if forward_seam <= 2.5 else "pingpong"
        if style == "forward":
            ordered = list(mattes)
            peak = None
        else:
            if args.peak_frame is not None:
                peak = args.peak_frame
            else:
                peak = choose_peak(motion(raw), max(1, len(raw) // 3))
            if peak < 1 or peak >= len(mattes):
                die("--peak-frame must be between 1 and %d." % (len(mattes) - 1))
            ordered = list(mattes[: peak + 1]) + list(mattes[peak - 1:0:-1])
        save_sequence(ordered, output)
        audit = audit_frames(ordered)
        report.update(audit)
        report["loop_style"] = style
        report["peak_frame"] = peak
        report["forward_seam_diff"] = round(forward_seam, 4)
        report["output"] = str(output)
        groups.append(("loop", ordered))
    else:
        enter_at = args.enter_frame
        if enter_at is None:
            enter_at = choose_peak(motion(raw), max(1, len(raw) // 8))
            # Prefer the first sustained low-motion frame after the opening move.
            diffs = motion(raw)
            enter_at = max(1, min(enter_at, len(mattes) - 2))
        if enter_at < 1 or enter_at >= len(mattes) - 1:
            die("--enter-frame must be between 1 and %d." % (len(mattes) - 2))
        enter = list(mattes[: enter_at + 1])
        loop = pingpong(mattes[enter_at:])
        exit_frames = list(reversed(enter))
        prefix = args.clip_name
        if prefix:
            dirs = {
                "enter": output / (prefix + "_enter"),
                "loop": output / (prefix + "_loop"),
                "exit": output / (prefix + "_exit"),
            }
        else:
            dirs = {
                "enter": output / "enter",
                "loop": output / "loop",
                "exit": output / "exit",
            }
        parts = {}
        for name, frames in (("enter", enter), ("loop", loop), ("exit", exit_frames)):
            save_sequence(frames, dirs[name])
            parts[name] = audit_frames(frames)
            parts[name]["output"] = str(dirs[name])
            groups.append((name, frames))
        report["enter_frame"] = enter_at
        report["parts"] = parts
        report["frames"] = {k: parts[k]["frames"] for k in parts}
        report["width"] = parts["loop"]["width"]
        report["height"] = parts["loop"]["height"]
        report["green_spill_pixels"] = sum(parts[k]["green_spill_pixels"] for k in parts)
        report["magenta_pixels"] = sum(parts[k]["magenta_pixels"] for k in parts)
        report["corner_alpha_max"] = max(parts[k]["corner_alpha_max"] for k in parts)
        report["seam_diff"] = parts["loop"]["seam_diff"]
        report["junction_diff"] = {
            "enter_last_to_loop_first": round(seam_diff(enter[-1], loop[0]), 4),
            "loop_last_to_loop_first": round(seam_diff(loop[-1], loop[0]), 4),
            "loop_last_to_exit_first": round(seam_diff(loop[-1], exit_frames[0]), 4),
        }
        report["output"] = str(output)

    if args.qa_sheet:
        qa_sheet(groups, Path(args.qa_sheet).expanduser())
        report["qa_sheet"] = str(Path(args.qa_sheet).expanduser())

    print(json.dumps(report, ensure_ascii=False))


if __name__ == "__main__":
    main()
