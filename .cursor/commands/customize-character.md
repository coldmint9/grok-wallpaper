---
name: customize-character
description: 用一张角色图同时生成、验收并激活自定义动态壁纸和桌宠 / Generate, verify, install and activate both a layered live wallpaper and a desktop pet from one character image.
---

# /customize-character

用户给出本命令和一张角色参考图后，不要停下来等确认。一次完成同一角色的分层动态壁纸和桌宠，验收通过后激活两个包。目前仅支持 macOS。

If no character image is attached, ask for one and stop. Otherwise run the full pipeline without asking for preview approval.

## 输入 / Input

- 必填：一张角色参考图。两个包使用同一张图，保持身份、服装、配色和画风。
- 可选：角色 slug（小写字母、数字、下划线或短横线，以小写字母或数字开头，最长 53 个字符）。未给时根据角色生成。生成的两个包固定命名为 `<slug>_office_v1` 和 `<slug>_pet_v1`。
- 可选：房间风格、壁纸人物落位 `placement`（`x`、`y`、`scale`）、桌宠步态 `stride` / `glide` / `hop`。
- 默认桌宠生成 7 个基础动作，缺少的扩展动作会自动回退到最接近的基础动作。用户要求完整桌宠时，再生成完整 23 段。
- 开始前检查目标目录。已有同名包时换一个 slug，除非用户明确要求覆盖，否则不要设置 `force`。不要覆盖内置包 `office_2k_v1` 和 `desktop_pet_v1`。

先读取技能 `create-wallpaper-pack` 和 `create-pet-pack`。记录当前激活的壁纸和桌宠（`GET http://127.0.0.1:4789/status`），以便验收失败时恢复。壁纸和桌宠的帧序列放在两个分开的目录中。

## 1. 生成 3:4 分层动态壁纸

- 用户要求自定义房间时，生成空房间 `room_clean_2k.jpg`（2560×1440，画面里不能有人物）和 `window_glass_mask_layered.png`（玻璃为不透明白，其余透明）。需要换窗外景色时再生成 `skies/sky_dawn.jpg`、`sky_day.jpg`、`sky_sunset.jpg`、`sky_night.jpg`。其他情况复用默认房间 `office_2k_v1`。
- 生成 5 段原生 3:4、1080p 级别（1248×1664）、24fps、纯绿幕 `#00FF00` 的桌前视频：
  - `desk_idle_loop`：放松呼吸、眨眼
  - `desk_stretch`：伸懒腰后回到待机
  - `desk_typing_focused`：专注打字，眼睛看着屏幕
  - `desk_thinking_crossed`：思考，眼睛看着屏幕
  - `desk_done_cheer`：完成时欢呼，再回到待机
- 每段从同一待机姿势出发。工作时视线保持在屏幕上。

## 2. 生成 9:16 桌宠

- 用同一张参考图生成 9:16、720×1280、纯绿幕 `#00FF00` 的站姿中枢图，全身入画，双脚落在同一基线，人物水平居中。桌宠视频统一为 24fps。
- 生成 7 个基础动作：`idle`、`thinking`、`working`、`speaking`、`celebrating`、`crouch`、`walk_cycle`。
- `walk_cycle` 朝右，从头到尾按正向时间播放，首尾姿态自然衔接。不能使用 `pingpong`，也不能拼接倒放帧。站立或转身的帧必须保持原地，移动速度为零。
- 完整桌宠再生成 `pet_dock_sit`、`pet_wall_lean`、`pet_working_read`、`pet_working_notes`、`pet_browse_x` 和单段 `pet_x_like`。持续动作必须拆成 `enter`（站姿进入定格）、`loop`（定格姿势的小幅循环）、`exit`（回到站姿）。

## 3. 抠图与编码前验收

调用 MCP `matte_chroma_video`，输出文件夹名等于片段名，例如 `<work>/wallpaper_frames/desk_idle_loop` 和 `<work>/pet_frames/walk_cycle`。使用纯色键和中性去绿溢，不提升红或蓝通道。

- 壁纸循环和其他基础循环：`mode: "loop"`。
- 桌宠走路：`mode: "loop"`、`loop_style: "forward"`。随后确认所有帧都按原视频正向排列，没有倒放帧。
- 持续动作：`mode: "three-part"`，传入 `enter_frame` 和 `clip_name`。残留绿色墙板时加 `wall_clean: true`。
- `pet_x_like`：已经回到起始姿势时用 `mode: "oneshot"`，否则用 `mode: "loop"`。

对两个包的每一帧做逐帧 Alpha 检查：

- `green_spill_pixels`、`magenta_pixels`、`corner_alpha_max` 必须全为 0。逐帧确认没有绿色或橄榄色边缘。
- 检查主体内部 Alpha 是否骤降（例如躯干、腿部透出背景），以及背后残影。在深色和浅色背景上完整播放检查边缘。
- 循环接缝必须平滑，尺寸和帧率符合上述规格。
- 任一片段不合格，只重做该片段并重新检查。通过前不要安装或激活。

## 4. 编码安装

两个包都通过抠图验收后，用 MCP `encode_and_install_pack` 分别编码为带 Alpha 的 HEVC `.mov`。先以未激活状态安装：

```json
{
  "kind": "wallpaper",
  "slug": "<slug>_office_v1",
  "sequences_dir": "/absolute/path/to/wallpaper_frames",
  "placement": { "x": 0.55, "y": 0.52, "scale": 1.0 },
  "activate": false
}
```

```json
{
  "kind": "desktop_pet",
  "slug": "<slug>_pet_v1",
  "sequences_dir": "/absolute/path/to/pet_frames",
  "walk_style": "stride",
  "walk_facing": "right",
  "activate": false
}
```

- 自定义房间文件所在目录传给壁纸的 `room_dir`。
- 壁纸安装到 `~/Library/Application Support/AgentLiveWallpaper/packs/<slug>_office_v1/`；桌宠安装到 `~/Library/Application Support/AgentLiveWallpaper/pet-packs/<slug>_pet_v1/`。
- 桌宠按角色自己的走路素材自动校准并写入独立的 `pet.json`。普通行走用 `stride`，漂浮或飞行角色用 `glide`，跳跃角色用 `hop`。检查返回的 `calibration` 和 `pet.json`：`id` 为 `<slug>_pet_v1`，`walk.frameSpeeds` 长度等于 `walk_cycle` 帧数，站立和转身帧为 0。不要照搬其他角色的步态参数。
- 校准失败或需要重算时，用插件 Python 环境运行 `plugin/scripts/calibrate-walk.py <已安装桌宠目录> --style <style> --facing right`。
- 用 `wallpaper_validate_pack` 校验两个已安装包（桌宠传 `type: "desktop_pet"`）。把每个编码后的 `.mov` 用保留 Alpha 的解码器逐帧解码，确认透明通道仍在，并复查绿色边缘、内部透明和分辨率。不要用只输出 RGB 的解码结果判断 Alpha。

## 5. 激活与真机验收

两个包都通过编码后检查，再激活：

```bash
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/packs/activate \
  -H 'Content-Type: application/json' \
  -d '{"slug":"<slug>_office_v1"}'

curl --noproxy '*' -s -X POST http://127.0.0.1:4789/pet \
  -H 'Content-Type: application/json' \
  -d '{"pack":"<slug>_pet_v1","enabled":true}'
```

- 在正在运行的 macOS App 中，让壁纸通过 `wallpaper_set_state` 切换 `idle`、`working`、`thinking`、`stretch`、`celebrate` 等状态，覆盖全部 5 段视频。每个循环片段连续播放至少 2 个完整循环；单段动作至少播放 2 次。
- 桌宠通过 `control_pet` 检查各个动作，尤其是 `walk_cycle` 连续至少 2 个完整循环：只向前走，左右方向正确，脚步与移动速度一致，站立时不滑动。
- 检查循环衔接和状态切换是否有黑屏、闪烁、跳帧，以及 `failed_frames` 和 `decode_failures` 是否新增。确认所有窗玻璃和反射区域随天气或状态同步变化，人物光影与背景自然贴合。
- 有肉眼可见的黑屏、抠图穿帮或残影时，修复对应片段并重测。无法通过时恢复之前的壁纸和桌宠，如实报告失败原因，不要宣称已交付。
- 如果已有素材已经编码、安装并通过上述完整验收，可以直接复核和激活这些成品，不要重复抠图或编码。

## 6. 完成

最后让两个角色回到 `idle`（桌宠用 `control_pet` 设为 `auto` 恢复自动响应）。读取 `GET /status`，确认 `activePack` 为 `<slug>_office_v1`，`pet.pack` 为 `<slug>_pet_v1` 且 `pet.enabled` 为 `true`。向用户报告两个安装路径、各片段规格、Alpha 审计结果和真机激活状态。
