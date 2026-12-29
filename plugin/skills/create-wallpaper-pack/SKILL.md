---
name: create-wallpaper-pack
description: Create and install a seamless macOS live wallpaper with a native 3:4 transparent desk character, a 2K room, and four skies, or prepare a separate 9:16 desktop pet pack.
---

# Create a custom wallpaper pack

Turn **one user-supplied character image + one short scene description** into a complete AgentLiveWallpaper pack. Use whatever image-generation, image-editing, and video-generation tools your agent provides. Do not require a specific model or API key.

If the user did not provide a character image, ask for one. If they omitted the scene, choose a fitting interior with windows. Use only images the user is allowed to use. Keep the character's identity, clothing, colors, and art style consistent with the reference.

Run the MCP server on the Mac that runs AgentLiveWallpaper.

## One command / 一键自定义

If the user runs `/customize-wallpaper` with a character image, follow `plugin/commands/customize-wallpaper.md` and do not stop for preview approval.

Preferred local steps on the Mac that runs the app:

1. Generate the five native 3:4 green-screen desk videos.
2. Call MCP `matte_chroma_video` for each video with `mode: "loop"`. Require `green_spill_pixels = 0`, `magenta_pixels = 0`, and `corner_alpha_max = 0`.
3. Call MCP `encode_and_install_pack` with `kind: "wallpaper"`, the slug, `sequences_dir`, optional `placement`, and `activate: true`.

`matte_chroma_video` runs `plugin/scripts/matte-chroma.py`. `encode_and_install_pack` runs `plugin/scripts/encode-alpha.swift`, writes `pack.json` and `STATE_MACHINE.json`, copies the default room unless `room_dir` is given, validates the pack, installs it under `~/Library/Application Support/AgentLiveWallpaper/packs/<slug>/`, and hot-activates it. Built-in slug `office_2k_v1` is refused unless `force: true`.

The manual encoder commands below remain valid when the MCP tools are unavailable.

 If you generate assets in the cloud, transfer the finished pack directory to that Mac before installing it.

## Output layout

Create a working directory outside the repository, named with a lowercase slug such as `cyber_study`:

```text
cyber_study/
  pack.json
  STATE_MACHINE.json
  layered/
    room_clean_2k.jpg
    window_glass_mask_layered.png
    layered_lights_on_add.png
    layered_lights_off_mul.png
    desk_idle_loop.mov
    desk_typing_focused.mov
    desk_thinking_crossed.mov
    desk_stretch.mov
    desk_done_cheer.mov
    audio/
      typing_loop.m4a       # optional
      cheer_clap.m4a        # optional
  neutral/
    hub_idle.png
    hub_work.png
  clips/                   # optional classic playback
    waking.mp4
    idle.mp4
    listening.mp4
    thinking.mp4
    searching.mp4
    loading.mp4
    working.mp4
    writing.mp4
    celebrate.mp4
  skies/
    sky_dawn.jpg
    sky_day.jpg
    sky_sunset.jpg
    sky_night.jpg
  masks/
    window_glass_mask.png
```

The 16:9 room, glass masks, lightmaps, skies and compatibility videos are 2560×1440. All five transparent desk clips share a tightly framed **3:4, 1248×1664** canvas at 24 fps. Generate these character videos natively at 1248×1664 when the video tool supports it; do not upscale a low-resolution video and describe it as native.

Keep intermediate PNG sequences outside the pack and avoid symbolic links. For layered-only installation, include both JSON files and the full `layered/` directory. Omit `clips/`, classic masks and classic lightmaps. Supply all four skies for scene replacement or omit `skies/` to keep the room view. Keep matching state names including idle and each loopable flag. The example’s clipsDir and state file paths may remain or be omitted. The app automatically selects layered mode and hides the classic toggle.

The wallpaper and pet start idle. Only the pet responds to clicks. The local Grok Bot watcher polls persistence mtimes every 1.5 seconds. After more than seven seconds of silence, a burst spanning less than 12 seconds returns quietly to idle. Longer bursts (including exactly 12 seconds) trigger one celebration before idle. Manual overrides suppress the watcher for 25 seconds. Do not bake these transitions into looping footage.

Preview `POST /environment` with different `weather` and `sky_mode` values. Two drifting cloud layers change from white to amber or night blue-gray and thicken in overcast or storm conditions. Check sunny shafts of light, twinkling stars on clear nights, slanted rain and sliding droplets, lightning with a cool room pulse, and wind-blown snow at two depths. Keep all exterior effects behind the character inside the layered glass mask. They stop with wallpaper playback.

## 零抠图构图规范

1. 先生成完整的无人房间。左右两侧设置边缘平直的全景窗，中间留一整面实墙。把角色和动作的全部范围放在实墙前，抬手、起身、转身也要远离玻璃。若动作越界，调整构图或动作范围。
2. 窗户蒙版只标注建筑玻璃和固定遮挡物。禁止沿角色头发、肩膀或身体轮廓挖洞，也禁止扣掉动作经过的区域。左右所有可见窗格必须同步响应时间和天气。
3. 角色动画单独在纯色绿幕或蓝幕上生成，固定机位、画布和首尾帧。逐帧抠出透明通道，清除边缘溢色，在深浅底上检查发丝和半透明边缘。用 macOS 原生 HEVC with Alpha（MOV）交付。运行时用视频自带的 alpha 把角色合成到房间上。
4. 先隐藏角色检查整幅窗景，再逐个检查所有状态、循环接缝和切换过程。切换昼夜、晴雨和灯光，确认玻璃没有残留人物形状，角色没有绿边、暗边或矩形底色。

## Step 1: Generate the room, then the character anchors

1. Save a complete neutral daylight room as `layered/room_clean_2k.jpg`. Keep moving props such as the desk and chair in the character pass only. Generate aligned additive warm and multiplicative lights-off maps from the empty room, using the filenames above. Use black where `layered_lights_on_add.png` adds no light, and white where `layered_lights_off_mul.png` should not darken the room.
2. Reference the supplied character to create a relaxed seated pose on a uniform chroma background at **1248×1664 (3:4)**. Frame the character tightly so the character, desk, and chair fill most of the portrait canvas, while leaving enough margin for raised arms during stretching and cheering. Use one locked camera and identical prop positions.
3. The 3:4-capable renderer centers the character canvas in the 2560×1440 room, preserving its aspect ratio, with a maximum height of 1340 pixels and maximum width of 2560 pixels. At 1248×1664 this is approximately 1005×1340, centered horizontally, with 50 pixels above and below. Preview every pose in this position. See Step 4 for placement overrides.
4. Save composited resting and working reference images as `neutral/hub_idle.png` and `neutral/hub_work.png` for the compatibility path. Keep the chroma anchors separately for animation.

If the user describes an outdoor or windowless scene, adapt it to include a window when possible. If the scene must have no windows, tell the user that exterior sky and weather cannot be displayed unless a window is added.

## Step 2: Generate four exterior views and the window mask

Generate four full-frame 2560×1440 exterior views using the same camera perspective as the clean room. Paint the exterior as a continuous view across the whole frame, as if the interior were removed.

| File | Exterior |
| --- | --- |
| `skies/sky_dawn.jpg` | Soft pink and blue morning sky, low sun, most building lights off |
| `skies/sky_day.jpg` | Natural blue sky and daylight, no nighttime lights |
| `skies/sky_sunset.jpg` | Warm low sunlight and sunset clouds |
| `skies/sky_night.jpg` | Dark blue night sky, stars or moon, appropriate city lights |

Use the first exterior image as the reference for the other three. Keep buildings, horizon, and perspective aligned. Do not bake rain, snow, or lightning into these images; the app renders weather separately.

Create `layered/window_glass_mask_layered.png` at 2560×1440. Copy it to `masks/window_glass_mask.png` for compatibility when the architecture is identical.

- Trace each visible glass pane as a polygon.
- Exclude only architectural frames and static occluders such as curtains, plants and fixed furniture.
- Save an RGBA PNG: glass is white with alpha 255; everything else has alpha 0. Feather edges by about 1–2 pixels. Core Animation layer masks use the alpha channel.
- Overlay the mask in a translucent color on the empty room and every pose and inspect the result.

Example with Python and Pillow (replace the polygons with coordinates measured from the actual image):

```python
from PIL import Image, ImageDraw, ImageFilter

alpha = Image.new("L", (2560, 1440), 0)
draw = ImageDraw.Draw(alpha)
window_panes = [[(80, 80), (600, 80), (600, 800), (80, 800)]]
for pane in window_panes:
    draw.polygon(pane, fill=255)
alpha = alpha.filter(ImageFilter.GaussianBlur(1.5))
mask = Image.new("RGBA", alpha.size, (255, 255, 255, 0))
mask.putalpha(alpha)
mask.save("layered/window_glass_mask_layered.png")
mask.save("masks/window_glass_mask.png")
```

The runtime combines three independent controls. Do not bake a particular combination into the videos.

| Parameter | Values | Controls |
| --- | --- | --- |
| `sky_mode` | `auto`, `dawn`, `day`, `sunset`, `night` | Time of day and exterior view |
| `weather` | `auto`, `sunny`, `cloudy`, `rainy`, `thunderstorm`, `snowy` | Exterior weather and particles |
| `interior_lighting` | `auto`, `natural`, `warm_lamps`, `dim_focus`, `off` | Interior room lighting |

Any combination is valid. For example, `{"sky_mode":"day","weather":"thunderstorm","interior_lighting":"warm_lamps"}` shows a daytime thunderstorm with warm lamps on. Send any subset to `wallpaper_set_environment`; omitted values stay unchanged.

## Step 3: Generate transparent clips and compatibility videos

Use image-to-video with the same anchor image. Generate five clips at 24 fps:

| Transparent clip | Event | Motion | Default reference length |
| --- | --- | --- | --- |
| `layered/desk_idle_loop.mov` | `idle` | Relaxed breathing and blinking | 149 frames |
| `layered/desk_typing_focused.mov` | `working` | Focused typing, eyes on the screen | 145 frames |
| `layered/desk_thinking_crossed.mov` | `thinking` | Crossed legs, thoughtful expression, subtle movement | 145 frames |
| `layered/desk_stretch.mov` | `stretch` | Stretch once and return to idle | 145 frames |
| `layered/desk_done_cheer.mov` | `celebrate` | Cheer and clap once, then return to idle | 145 frames |

Every clip must start and end at the same idle hub pose so switching between states is seamless. Remove a duplicate endpoint only once. Matte every frame to straight-alpha RGBA PNG and remove green or blue spill. Keep natural secondary motion in hair and clothing.

Save frames outside the finished pack:

```text
~/Wallpapers/cyber_study_frames/
  desk_idle_loop/frame_0000.png ...
  desk_typing_focused/frame_0000.png ...
  desk_thinking_crossed/frame_0000.png ...
  desk_stretch/frame_0000.png ...
  desk_done_cheer/frame_0000.png ...
```

Encode from the engine repository root:

```bash
cd /Users/mint/workspace/grok-wallpaper
swift -O scripts/encode-alpha.swift ~/Wallpapers/cyber_study_frames --audit-png
swift -O scripts/encode-alpha.swift ~/Wallpapers/cyber_study_frames \
  --output-dir ~/Wallpapers/cyber_study/layered
swift -O scripts/encode-alpha.swift ~/Wallpapers/cyber_study_frames \
  --output-dir ~/Wallpapers/cyber_study/layered --verify-only
```

`--output-dir` is mandatory for encoding. The encoder discovers each state folder, reads all `frame_<number>.png` files in numeric order, and preserves the source dimensions. It supports 1248×1664, legacy 1280×720, 2560×1440, 720×1280, and other even dimensions, as well as arbitrary state folder names. Use `--state <name>` to encode only one state. It premultiplies straight alpha once and verifies the HEVC-with-Alpha MOV before saving.

Existing output files are not replaced unless you pass `--overwrite`. Writing into the built-in default packs or an app bundle additionally requires `--allow-default-output`; do not use either flag for a new custom pack. Legacy input layouts `<source>/png_sequences/<state>` and `<source>/png_sequences_2k/<state>` (with `--2k`) remain supported, but still require an explicit output directory.

### Optional action audio

Add optional AAC audio files at these exact paths:

- `layered/audio/typing_loop.m4a`: a seamless mechanical-keyboard loop, played while typing.
- `layered/audio/cheer_clap.m4a`: applause, played once with the cheer.

Use audio you are allowed to use, trim silence, and avoid clicks at the loop boundary. Convert with macOS, for example:

```bash
mkdir -p ~/Wallpapers/cyber_study/layered/audio
afconvert -f m4af -d aac ~/Wallpapers/typing.wav ~/Wallpapers/cyber_study/layered/audio/typing_loop.m4a
afconvert -f m4af -d aac ~/Wallpapers/cheer.wav ~/Wallpapers/cyber_study/layered/audio/cheer_clap.m4a
```

Action sounds are controlled separately from background music with `set_audio_enabled`. They are disabled by default.

For optional classic mode, composite the character over the same empty room for every state listed below. Skip this compatibility step for layered-only packs.

Use your video tool's first-frame and last-frame inputs. Generate about 6 seconds per clip at 24 fps, with a locked camera, no cuts, no text, no motion trails, and no changes to furniture. Prompt for natural breathing and subtle secondary motion in hair and clothing.

| State | Motion | First → last frame |
| --- | --- | --- |
| `waking` | Wake up, stretch gently, and settle | `hub_idle` → `hub_idle` |
| `idle` | Relaxed breathing and blinking | `hub_idle` → `hub_idle` |
| `listening` | Tilt the head and nod attentively | `hub_idle` → `hub_idle` |
| `thinking` | Look aside or rest a hand near the chin | `hub_idle` → `hub_idle` |
| `searching` | Scan the screen and scroll | `hub_work` → `hub_work` |
| `loading` | Wait patiently with small movements | `hub_work` → `hub_work` |
| `working` | Type or perform the scene's main work activity | `hub_work` → `hub_work` |
| `writing` | Write or type with focused attention | `hub_work` → `hub_work` |
| `celebrate` | Make a small joyful gesture and settle | `hub_idle` → `hub_idle` |

If the user wants the smallest possible difference between every pair of states, use `hub_idle` as both endpoints for all nine clips and have the work clips move into the working pose in the middle.

If the available video tool cannot lock both the first and last frames, use another available tool that can, or tell the user about the limitation. Do not claim a clip is seamless without checking it.

Normalize only the opaque compatibility clips with FFmpeg if it is available. H.264 discards alpha. You can reuse composites of the transparent desk clips for the classic states instead of generating nine separate animations. The transparent encoder above does not require FFmpeg.

```bash
ffmpeg -y -i input.mp4 \
  -vf "scale=2560:1440:force_original_aspect_ratio=increase:flags=lanczos,crop=2560:1440,fps=24" \
  -c:v libx264 -profile:v high -pix_fmt yuv420p -crf 18 -preset medium \
  -movflags +faststart -an clips/idle.mp4
```

Avoid cropping if the source is not 16:9; regenerate or outpaint it instead when cropping would cut off the scene.

Inspect every clip. Extract its first and last frames and compare them with the corresponding anchor. Check for identity changes, ghosting, camera movement, and character motion over the window mask. Regenerate only the clips that fail.

## Step 4: Write metadata and install

Write `pack.json`, replacing the example identifiers and name. To override the default centered fit, add one of these top-level entries. Coordinates are normalized from the upper left, increasing right and down. Both keys accept either form.

- `"layered":{"placement":{"x":0.55,"y":0.5,"scale":0.9}}` sets the center and a multiplier of the default fit (greater than zero, up to 4). Check for cropping.
- `"layered":{"characterRect":{"x":0.25,"y":0.1,"width":0.5,"height":0.85}}` centers the canvas proportionally inside a rectangle fully within the room. The app reports the resulting pixel bounds from the lower left in `GET /status` under `characterRect`.

```json
{
  "id": "cyber_study",
  "name": "Cyber Study",
  "version": "1.0.0",
  "resolution": [2560, 1440],
  "aspectRatio": "16:9",
  "nativeFps": 24,
  "supportedFpsOptions": [24, 30, 60, 120],
  "stateMachine": "STATE_MACHINE.json",
  "defaultState": "idle",
  "clipsDir": "clips",
  "skiesDir": "skies",
  "windowGlassMask": "masks/window_glass_mask.png",
  "states": ["waking", "idle", "listening", "thinking", "searching", "loading", "working", "writing", "celebrate"],
  "circadianLightingSupported": true,
  "layeredWindowSkySupported": true,
  "weatherEffectsSupported": true,
  "supportedWeatherConditions": ["sunny", "cloudy", "rainy", "thunderstorm", "snowy"]
}
```

Generate `STATE_MACHINE.json` in the pack directory:

```python
import json

states = ["waking", "idle", "listening", "thinking", "searching", "loading", "working", "writing", "celebrate"]
definitions = {}
for state in states:
    one_shot = state in ("waking", "celebrate")
    definitions[state] = {
        "file": f"clips/{state}.mp4",
        "grokbot_state": state,
        "loopable": not one_shot,
        "transitions_to": ["idle"] + [s for s in states if s not in ("idle", state)] if state != "idle"
            else [s for s in states if s != "idle"],
    }

machine = {
    "name": "Cyber Study",
    "version": "1.0.0",
    "aspect_ratio": "16:9",
    "resolution": [2560, 1440],
    "clip_duration_s": 6.0,
    "fps": 24,
    "seamless": {
        "method": "crossfade_0.5s_or_cut_on_hub_pose",
        "hub_pose_idle": "neutral/hub_idle.png",
        "hub_pose_work": "neutral/hub_work.png",
        "fade_in_out_s": 0.25,
        "recommended_crossfade_s": 0.5
    },
    "states": definitions,
    "default_flow": ["idle"],
    "bot_integration": {
        "on_user_message": "listening",
        "on_model_start": "thinking",
        "on_tool_call": "searching",
        "on_tool_wait": "loading",
        "on_tool_run": "working",
        "on_compose_reply": "writing",
        "on_done": "celebrate",
        "on_idle_timeout": "idle",
        "on_session_start": "waking"
    }
}
with open("STATE_MACHINE.json", "w", encoding="utf-8") as f:
    json.dump(machine, f, ensure_ascii=False, indent=2)
    f.write("\n")
```

Keep `idle` as the first transition of `waking` and `celebrate`; the app uses the first listed transition when a one-shot clip ends. Set `clip_duration_s` to the actual duration.

Call `wallpaper_list_packs` to check existing names. Validate without installing by calling `wallpaper_validate_pack` with `{"pack_dir":"/absolute/path/on/the/Mac/cyber_study"}`. On macOS, the validator uses AVFoundation and ImageIO to decode videos, check transparency in every layered frame, and decode images and optional audio. The first validation compiles a small Swift helper and caches it.

Then call `wallpaper_install_pack`:

```json
{
  "pack_dir": "/absolute/path/on/the/Mac/cyber_study",
  "slug": "cyber_study",
  "activate": true
}
```

Do not overwrite an existing pack unless the user asked to replace it. Only report success when the tool returns `activated: true`. If the pack installed but activation failed, leave the installed files in place and tell the user they can load the installed folder from the app's menu bar. After activation, switch through a few states with `wallpaper_set_state`, return to `idle`, and check a mixed environment combination.

## Desktop pet pack (9:16)

A desktop pet is a separate set of seven full-body transparent videos. It is not a wallpaper pack and does not use `pack.json` or `STATE_MACHINE.json`.

```text
desktop_pet_v1/
  idle.mov
  walk_cycle.mov
  crouch.mov
  thinking.mov
  working.mov
  speaking.mov
  celebrating.mov
```

- Use 9:16 portrait video, normally **720×1280**, at 24 fps, encoded as HEVC with Alpha. The built-in clips each contain 120 frames (5 seconds). Keep this duration for compatibility with the pet player's transition timing.
- Show the whole character. Keep the feet on the same baseline and the body centered horizontally across all clips, because resizing anchors the character at the feet.
- Make `walk_cycle` face right; the app mirrors it when walking left. Match the walking stride to a natural pace to reduce foot sliding.
- Start and end actions in a consistent standing pose. Include `crouch`, because clicking the pet chooses a random action that can include crouching.
- Encode into a separate custom directory:

```bash
cd /Users/mint/workspace/grok-wallpaper
swift -O scripts/encode-alpha.swift ~/Wallpapers/cyber_pet_frames \
  --output-dir ~/Wallpapers/cyber_pet
```

- Validate with `wallpaper_validate_pack`:

```json
{"pack_dir":"/Users/mint/Wallpapers/cyber_pet","type":"desktop_pet"}
```

After validation, put the seven files directly in `~/Library/Application Support/AgentLiveWallpaper/pet-packs/cyber_pet/`. Use a slug matching `[a-z0-9][a-z0-9_-]{0,63}`. Reserve `desktop_pet_v1` for the built-in pet. Open 桌宠设置 → 桌宠包, use MCP `control_pet` with `{"pack":"cyber_pet"}`, or send `POST /pet` with the same JSON. `GET /pet` returns discovered slugs in `packs` and the saved selection in `pack`. Switching checks all seven formats and first frames before replacing the current pet. An invalid selection leaves the current pet unchanged. Do not pass pet folders to `wallpaper_install_pack`.

## Final verification

Inspect every transparent frame for alpha errors, holes, and colored spill, and check composites on dark, light, and checkerboard backgrounds. On the Mac, play each state for at least two complete loops and check transitions back to idle. Report any unsupported or unverified behavior honestly.
