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
