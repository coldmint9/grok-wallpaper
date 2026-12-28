---
name: create-wallpaper-pack
description: Create and install a seamless 16:9 2K macOS live wallpaper with nine agent states and four day/night skies from one character image and a short scene description.
---

# Create a custom wallpaper pack

Turn **one user-supplied character image + one short scene description** into a complete AgentLiveWallpaper pack. Use whatever image-generation, image-editing, and video-generation tools your agent provides. Do not require a specific model or API key.

If the user did not provide a character image, ask for one. If they omitted the scene, choose a fitting interior with windows. Use only images the user is allowed to use. Keep the character's identity, clothing, colors, and art style consistent with the reference.

Run the MCP server on the Mac that runs AgentLiveWallpaper. If you generate assets in the cloud, transfer the finished pack directory to that Mac before installing it.

## Output layout

Create a working directory outside the repository, named with a lowercase slug such as `cyber_study`:

```text
cyber_study/
  pack.json
  STATE_MACHINE.json
  neutral/
    hub_idle.png
    hub_work.png
  clips/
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

All final images and videos are **2560×1440**. Keep intermediate files outside this directory. Do not include symbolic links.

## Step 1: Generate the two anchor images

1. Pass the user's character image as a reference to your image-generation or editing tool. Generate a 16:9 image of that character in the requested scene.
2. Use a locked camera, a complete opaque scene, and soft neutral daylight. Place the character near the center or slightly off-center, leaving quieter areas for desktop icons. Include clearly visible windows, preferably to the sides of the character, so the character does not cover them while moving.
3. Keep furniture and props present and solid throughout. No background removal is needed.
4. Resize to 2560×1440 without stretching and save as `neutral/hub_idle.png`. This is the relaxed resting pose.
5. Edit `hub_idle.png` to create `neutral/hub_work.png`: the same character leans slightly toward the work surface or holds the appropriate tool. Change only the character's pose. Composite the original background back around the edited character so windows, furniture, and lighting remain pixel-identical.

If the user describes an outdoor or windowless scene, adapt it to include a window when possible. If the scene must have no windows, tell the user that exterior sky and weather cannot be displayed unless a window is added.

## Step 2: Generate four exterior views and the window mask

Generate four full-frame 2560×1440 exterior views using the same camera perspective as `hub_idle.png`. Paint the exterior as a continuous view across the whole frame, as if the interior were removed.

| File | Exterior |
| --- | --- |
| `skies/sky_dawn.jpg` | Soft pink and blue morning sky, low sun, most building lights off |
| `skies/sky_day.jpg` | Natural blue sky and daylight, no nighttime lights |
| `skies/sky_sunset.jpg` | Warm low sunlight and sunset clouds |
| `skies/sky_night.jpg` | Dark blue night sky, stars or moon, appropriate city lights |

Use the first exterior image as the reference for the other three. Keep buildings, horizon, and perspective aligned. Do not bake rain, snow, or lightning into these images; the app renders weather separately.

Create `masks/window_glass_mask.png` at 2560×1440:

- Trace each visible glass pane as a polygon.
- Exclude window frames, curtains, plants, furniture, and the character, including the full area the character may move through.
- Save an RGBA PNG: glass is white with alpha 255; everything else has alpha 0. Feather edges by about 1–2 pixels. Core Animation layer masks use the alpha channel.
- Overlay the mask in a translucent color on both anchor images and inspect the result.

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
mask.save("masks/window_glass_mask.png")
```

The runtime combines three independent controls. Do not bake a particular combination into the videos.

| Parameter | Values | Controls |
| --- | --- | --- |
| `sky_mode` | `auto`, `dawn`, `day`, `sunset`, `night` | Time of day and exterior view |
| `weather` | `auto`, `sunny`, `cloudy`, `rainy`, `thunderstorm`, `snowy` | Exterior weather and particles |
| `interior_lighting` | `auto`, `natural`, `warm_lamps`, `dim_focus`, `off` | Interior room lighting |

Any combination is valid. For example, `{"sky_mode":"day","weather":"thunderstorm","interior_lighting":"warm_lamps"}` shows a daytime thunderstorm with warm lamps on. Send any subset to `wallpaper_set_environment`; omitted values stay unchanged.

## Step 3: Generate nine first/last-frame-locked videos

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

The app crossfades between states. If the user wants the smallest possible difference between every pair of states, use `hub_idle` as both endpoints for all nine clips and have the work clips move into the working pose in the middle.

If the available video tool cannot lock both the first and last frames, use another available tool that can, or tell the user about the limitation. Do not claim a clip is seamless without checking it.

Normalize each clip with FFmpeg:

```bash
ffmpeg -y -i input.mp4 \
  -vf "scale=2560:1440:force_original_aspect_ratio=increase:flags=lanczos,crop=2560:1440,fps=24" \
  -c:v libx264 -profile:v high -pix_fmt yuv420p -crf 18 -preset medium \
  -movflags +faststart -an clips/idle.mp4
```

Avoid cropping if the source is not 16:9; regenerate or outpaint it instead when cropping would cut off the scene.

Inspect every clip. Extract its first and last frames and compare them with the corresponding anchor. Check for identity changes, ghosting, camera movement, and character motion over the window mask. Regenerate only the clips that fail.

## Step 4: Write metadata and install

Write `pack.json`, replacing the example identifiers and name:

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
    "default_flow": states + ["idle"],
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

Call `wallpaper_list_packs` to check existing names, then call `wallpaper_install_pack`:

```json
{
  "pack_dir": "/absolute/path/on/the/Mac/cyber_study",
  "slug": "cyber_study",
  "activate": true
}
```

Do not overwrite an existing pack unless the user asked to replace it. Only report success when the tool returns `activated: true`. If the pack installed but activation failed, leave the installed files in place and tell the user they can load the installed folder from the app's menu bar. After activation, switch through a few states with `wallpaper_set_state`, return to `idle`, and check a mixed environment combination.
