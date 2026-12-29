---
name: customize-pet
description: 用一张角色图全自动生成并安装自定义桌宠 / Generate, matte, split enter-loop-exit, encode, install and activate a custom desktop pet from one character image.
---

# /customize-pet

用户给出本命令和一张角色参考图后，不要停下来等确认。一次做完生成、抠像、三段拆分、编码、安装和热切换。目前仅支持 macOS。

If no character image is attached, ask for one and stop. Otherwise run the full pipeline.

## 输入 / Input

- 必填：角色参考图。
- 可选：slug。不要使用内置名 `desktop_pet_v1`。
- 可选：只做 7 个基础动作，或做完整 23 段（含三段式 Dock 坐下、靠墙、翻书、记笔记、刷 X，以及 `pet_x_like`）。未说明时做完整包。

## 动作拆分 / enter → loop → exit

持续动作必须拆成三段，不能把“坐下再站起来”做成一个循环：

- `enter`：从站姿进入定格姿势
- `loop`：保持该姿势做小幅度循环
- `exit`：从定格姿势回到站姿

适用：`pet_dock_sit`、`pet_wall_lean`、`pet_working_read`、`pet_working_notes`、`pet_browse_x`。`pet_x_like` 是单段庆祝。

## 全自动流程 / Pipeline

1. 用参考图生成 9:16、720×1280、纯绿幕 `#00FF00` 的站姿中枢图，全身入画，双脚落在同一基线，人物水平居中。
2. 从这张站姿生成 7 个基础动作：`idle`、`thinking`、`working`、`speaking`、`celebrating`、`crouch`、`walk_cycle`。`walk_cycle` 朝右。
3. 完整包再生成 5 组持续动作和 `pet_x_like`。持续动作可以是一段从站姿进入并保持的视频；若保持段太短，从定格帧续生保持循环。
4. 调用 MCP `matte_chroma_video`：
   - 基础循环和 `pet_x_like`：`mode: "loop"` 或单段庆祝用 `mode: "oneshot"`，输出文件夹名等于片段名。
   - 持续动作：`mode: "three-part"`，传入 `enter_frame`（进入定格姿势的帧号）和 `clip_name`（例如 `pet_dock_sit`）。输出 `<clip_name>_enter`、`<clip_name>_loop`、`<clip_name>_exit`。
   - 靠墙片段如果生成了绿色墙板，加上 `wall_clean: true`。
   - 审计必须满足绿溢为 0、品红边为 0、角落 alpha 为 0，循环接缝平滑。
5. 调用 MCP `encode_and_install_pack`：

```json
{
  "kind": "desktop_pet",
  "slug": "custom_pet",
  "sequences_dir": "/absolute/path/to/pet_frames",
  "activate": true
}
```

   它会编码透明 `.mov`，校验 7 个基础片段，安装到 `~/Library/Application Support/AgentLiveWallpaper/pet-packs/<slug>/`，并通过 `POST /pet` 热切换。
6. 用 `control_pet` 确认当前 `pack` 是这个 slug。报告路径、审计和激活结果。

细节见技能 `create-pet-pack`。
