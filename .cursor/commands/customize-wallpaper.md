---
name: customize-wallpaper
description: 用一张角色图全自动生成并安装自定义动态壁纸 / Generate, matte, encode, install and activate a custom live wallpaper from one character image.
---

# /customize-wallpaper

用户给出本命令和一张角色参考图后，不要停下来等确认。按下面顺序一次做完，直到自定义壁纸已经在正在运行的 macOS App 里激活。目前仅支持 macOS。

The user attached a character image, and may also name a room style, a pack slug, or a placement. If no image is attached, ask for one and stop. Otherwise finish the whole pipeline without asking for preview approval.

## 输入 / Input

- 必填：角色参考图。保持身份、服装、配色和画风。
- 可选：房间风格、包名 slug（小写字母、数字、下划线或短横线）、人物落位 `placement`（`x`、`y`、`scale`）。
- 未给 slug 时，用角色或场景生成一个，例如 `custom_desk`。不要使用内置名 `office_2k_v1`。

## 全自动流程 / Pipeline

1. 准备 16:9 2K 房间。
   - 用户要求自定义房间时，生成空房间 `room_clean_2k.jpg`（2560×1440，画面里不能有人物），以及 `window_glass_mask_layered.png`（玻璃为不透明白，其余透明）。需要换窗外景色时再生成 `skies/sky_dawn.jpg`、`sky_day.jpg`、`sky_sunset.jpg`、`sky_night.jpg`。
   - 用户没有要求换房间时，复用默认房间。`encode_and_install_pack` 会从 `office_2k_v1` 复制房间、玻璃遮罩、灯光图和天空。
2. 以参考图为角色，生成 5 段原生 3:4、1248×1664、24fps、纯绿幕 `#00FF00` 的桌前状态视频：
   - `desk_idle_loop`：放松呼吸、眨眼
   - `desk_stretch`：伸懒腰后回到待机
   - `desk_typing_focused`：专注打字，眼睛看着屏幕
   - `desk_thinking_crossed`：思考，眼睛看着屏幕
   - `desk_done_cheer`：完成时欢呼，再回到待机
   工作时视线保持在屏幕上，不要看镜头。每段从同一待机姿势出发。
3. 对每段视频调用 MCP `matte_chroma_video`：
   - `mode: "loop"`，`loop_style: "pingpong"`，输出到工作目录下以片段命名的文件夹，例如 `.../frames/desk_idle_loop`。
   - 使用纯色键和中性去绿溢。不要用分割模型，不要提升红或蓝通道。
   - 检查返回的审计：`green_spill_pixels` 为 0，`magenta_pixels` 为 0，`corner_alpha_max` 为 0。不合格就重做该段，不要安装。
4. 调用 MCP `encode_and_install_pack`：

```json
{
  "kind": "wallpaper",
  "slug": "custom_desk",
  "sequences_dir": "/absolute/path/to/frames",
  "placement": { "x": 0.55, "y": 0.52, "scale": 1.0 },
  "activate": true
}
```

   它会把透明 PNG 编成 HEVC-with-Alpha `.mov`，写入 `pack.json` 和 `STATE_MACHINE.json`，校验后安装到 `~/Library/Application Support/AgentLiveWallpaper/packs/<slug>/`，并热激活。自定义房间文件放在 `room_dir` 指向的目录里。
5. 用 `get_status` 确认 `activePack` 是这个 slug。向用户报告安装路径、审计结果和是否已激活。

素材规范见技能 `create-wallpaper-pack`。
