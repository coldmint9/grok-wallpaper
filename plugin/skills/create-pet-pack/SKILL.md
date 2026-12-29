---
name: create-pet-pack
description: Create and install a 9:16 desktop pet pack, including three-part enter, loop and exit clips, then hot-switch it in AgentLiveWallpaper.
---

# Create a desktop pet pack

Turn one character reference image into a transparent 9:16 desktop pet. Use whatever image and video generation tools the agent has. Keep the character identity, clothing, colors and art style.

If the user runs `/customize-pet`, follow that command and finish installation without waiting for preview approval.

## Pack layout

Install directory:

```text
~/Library/Application Support/AgentLiveWallpaper/pet-packs/<slug>/
  pack.json                 # optional, {"type":"desktop_pet"}
  idle.mov
  thinking.mov
  working.mov
  speaking.mov
  celebrating.mov
  crouch.mov
  walk_cycle.mov
  pet_dock_sit_enter.mov    # optional three-part actions
  pet_dock_sit_loop.mov
  pet_dock_sit_exit.mov
  pet_wall_lean_enter.mov
  pet_wall_lean_loop.mov
  pet_wall_lean_exit.mov
  pet_working_read_enter.mov
  pet_working_read_loop.mov
  pet_working_read_exit.mov
  pet_working_notes_enter.mov
  pet_working_notes_loop.mov
  pet_working_notes_exit.mov
  pet_browse_x_enter.mov
  pet_browse_x_loop.mov
  pet_browse_x_exit.mov
  pet_x_like.mov
```

The seven core clips are required. Videos are HEVC with alpha, 9:16, normally 720×1280, 24 fps. Show the whole character. Keep feet on one baseline and the body centered. `walk_cycle` faces right.

Do not use the built-in slug `desktop_pet_v1` unless the user explicitly asks to replace it and `force: true` is set.

## Three-part sustained actions

A sustained pose is not one clip that enters and leaves. Split it:

1. `enter`: standing hub pose moves into the held pose.
2. `loop`: stay in the held pose and loop a small natural motion.
3. `exit`: leave the held pose and return to standing.

| Action | enter | loop | exit |
| --- | --- | --- | --- |
| Dock sit | stand, then sit | stay seated | stand up |
| Wall lean | stand, then lean | stay leaning | stand straight |
| Read | open the book | keep turning pages | put the book away |
| Notes | take out the notebook | keep writing | put it away |
| Browse X | take out the phone | keep scrolling | put the phone away |

`pet_x_like` is a single celebration clip.

`matte_chroma_video` with `mode: "three-part"` writes this split:

- `enter` = frames `0..enter_frame`
- `loop` = ping-pong of frames from `enter_frame` to the end
- `exit` = reverse of `enter`

Pass `enter_frame` as the source frame where the held pose begins. Pass `clip_name` so folders are named `<clip_name>_enter`, `<clip_name>_loop`, `<clip_name>_exit`.

## Pipeline

1. Generate a 9:16 standing `#00FF00` hub image from the reference photo.
2. Generate the core actions, and the sustained actions when a full pack is requested.
3. Matte each green-screen video with MCP `matte_chroma_video`.
   - Core loops: `mode: "loop"`.
   - Sustained actions: `mode: "three-part"`.
   - `pet_x_like`: `mode: "oneshot"` if the clip already returns to the start, otherwise `mode: "loop"`.
   - Use `wall_clean: true` when a generated green wall panel remains.
   - The key is pure chroma key: `lo = 42`, `hi = max(135, bg_ge * 0.72)`, with neutral despill that never boosts red or blue.
   - Reject the clip if `green_spill_pixels`, `magenta_pixels`, or `corner_alpha_max` is not 0, or if the loop seam jumps.
4. Put every sequence folder under one `sequences_dir`, named exactly like the output movie without `.mov`.
5. Call MCP `encode_and_install_pack`:

```json
{
  "kind": "desktop_pet",
  "slug": "custom_pet",
  "sequences_dir": "/absolute/path/to/pet_frames",
  "activate": true
}
```

This encodes with `plugin/scripts/encode-alpha.swift`, validates the seven core movies, installs the pack, and calls `POST /pet` with the new slug when `activate` is true.

6. Confirm with `control_pet` that the active pack changed. If activation fails, the installed files are still reported; do not claim the pet switched.

## Manual fallback

```bash
python3 plugin/scripts/matte-chroma.py --input raw.mp4 --output-dir frames/idle --mode loop
python3 plugin/scripts/matte-chroma.py --input sit.mp4 --output-dir frames --mode three-part --enter-frame 48 --clip-name pet_dock_sit
swift -O plugin/scripts/encode-alpha.swift frames --output-dir /tmp/custom_pet
```

## Per-character walk profile

Each pet pack can carry a `pet.json` that tells the app how this character walks:

```json
{
  "id": "custom_pet",
  "name": "Custom Pet",
  "walk": {
    "style": "stride",
    "facing": "right",
    "speedRatio": 0.15,
    "minSpeedFactor": 0.0,
    "bobAmplitude": 0.0,
    "bobHz": 0.0,
    "frameSpeeds": [1.0, 0.9]
  }
}
```

- `style`: `stride`, `glide` (gentle hover bob) or `hop`.
- `facing`: native direction of `walk_cycle.mov`; the app mirrors the sprite when walking the other way.
- `speedRatio`: travel speed in pet-window heights per second at frame weight 1.0, so resizing the pet keeps the stride matched.
- `frameSpeeds`: one weight per `walk_cycle` frame. Standing and turnaround frames are `0`, so the pet never slides while standing.
- Optional `anchors.seatBottomRatio` and `anchors.wallPadding` override the Dock-sit and wall-lean placement.

`encode_and_install_pack` runs `plugin/scripts/calibrate-walk.py` automatically for `kind: "desktop_pet"` and reports the result as `calibration`. Pass `walk_style` and `walk_facing` to override detection. To recalibrate by hand:

```bash
plugin/.venv/bin/python plugin/scripts/calibrate-walk.py <pet-pack-dir> --style stride --facing auto
```

The seven core clips are required. The extended clips (`pet_dock_sit_*`, `pet_wall_lean_*`, `pet_working_read_*`, `pet_working_notes_*`, `pet_browse_x_*`, `pet_x_like`) are optional; when one is missing the app plays the nearest core pose (`working` for read/notes, `idle` for dock sit, wall lean and browse X, `celebrating` for `pet_x_like`).

## Walk cycle loop guard

`walk_cycle` must loop forward only. A ping-pong loop plays the second half in reverse, so the character walks backward (moonwalk). When the input, output directory, or `clip_name` contains `walk_cycle`, `matte_chroma_video` defaults `loop_style` to `forward` unless the caller explicitly passes `loop_style`. Generate the walk so its last frame matches the first frame (same hub image as start and end), then keep `loop_style: "forward"`.
