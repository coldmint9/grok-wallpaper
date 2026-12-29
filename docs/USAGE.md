# Grok Wallpaper 使用说明

本文介绍本仓库构建的 macOS 应用。更新应用包后，退出旧进程并重新启动，菜单和本地接口才会使用新版本。

## 1. 快速启动与菜单栏控制

### 启动

直接运行已构建的应用：

```bash
open /Users/mint/workspace/grok-wallpaper/release/AgentLiveWallpaper.app
curl --noproxy '*' -s http://127.0.0.1:4789/status
```

需要重新编译时，先从菜单栏选择「退出 AgentLiveWallpaper」，再运行：

```bash
cd /Users/mint/workspace/grok-wallpaper
bash scripts/build-app.sh
```

构建需要 macOS 13+ 和 Xcode Command Line Tools。构建脚本会删除并重建整个 `release/AgentLiveWallpaper.app`，默认构建后自动启动；加 `--no-launch` 只构建。应用没有 Dock 图标，点击屏幕顶部菜单栏的电视图标即可打开菜单。

### 动态壁纸与桌宠

| 功能 | 当前操作 |
| --- | --- |
| 动态壁纸 | 启用后显示，位于桌面图标下方，鼠标会穿透壁纸。 |
| 暂停壁纸 | 菜单栏「暂停动态壁纸」；再次点击「恢复动态壁纸」。全屏应用遮挡时可自动暂停。 |
| 关闭壁纸，只保留桌宠 | 菜单栏「关闭动态壁纸 / Live Wallpaper」，或调用第 5 节的 `POST /wallpaper`。 |
| 分层模式 | 勾选「透明角色图层（关闭使用经典版）」。空房间、窗外景色和透明人物分开渲染，固定 24 fps。 |
| 经典 2K 模式 | 取消勾选同一项，播放人物和背景合成在一起的 `clips/*.mp4`。这不会关闭壁纸。 |
| 切换壁纸动作 | 菜单栏「切换动作状态」，或通过下面的接口发送事件。 |
| 加载自定义壁纸 | 菜单栏「加载自定义壁纸包...」，选择包含 `STATE_MACHINE.json` 的文件夹。可以是任意位置的外部文件夹。 |
| 开启桌宠 | 勾选「桌宠模式（桌面悬浮）」。桌宠悬浮在其他窗口前面；再次点击关闭。 |

### 桌宠互动

- **调整大小**：「桌宠设置 → 调整人物大小」，可选小 220、中 300、大 380、特大 460 pt。这里的尺寸指桌宠窗口宽度，走路速度会随尺寸变化。
- **移动模式**：「桌宠设置 → 移动模式」，可选「跟随鼠标」「自由漫游」「原地待机」。跟随鼠标时，人物会左右转身走向鼠标的水平位置，靠近后停下。
- **点击与拖动**：单击人物会随机触发蹲下、欢呼、说话、思考或工作，不会连续两次触发同一个动作。按住拖动可以改变位置。
- **穿透模式**：开启后点击会穿过人物，落到后面的窗口。要恢复点击互动，在菜单栏关闭「穿透模式」。
- **恢复自动**：在「手动测试」中指定的动作通常会一直保持。选择「桌宠设置 → 恢复自动」，或发送 `{"state":"auto"}`，即可重新跟随 Agent 事件。
- **回到主屏底部**：在「桌宠设置」中选择同名选项。

桌宠默认原地待机，可选择跟随鼠标或自由漫游。壁纸本身不接收鼠标点击，点击动作只适用于桌宠。

### 天气、昼夜、灯光、帧率和音乐

「昼夜天际线」「窗外天气」「室内灯光」三项互不影响。

| 菜单 | 选项 |
| --- | --- |
| 昼夜天际线 | 自动、清晨、白天、黄昏、深夜、关闭换天 |
| 窗外天气 | 自动跟随当地实时天气、晴、多云、雨、雷雨、雪 |
| 室内灯光 | 自动、自然光、暖色台灯、暗调护眼、关闭室内光效 |
| 帧率调节 | 仅经典模式显示，可选 24、30、60、120 fps。高帧率需要先用 FFmpeg 生成对应视频，否则仍播放原视频。分层模式固定 24 fps。 |
| 背景音乐 | 导入本地音乐文件或文件夹，播放、暂停、切换下一首，音量 20%–100%。 |

「分层动作音效（打字、欢呼）」默认关闭，可独立于背景音乐开关。

分层模式通过玻璃蒙版在人物后方绘制两层不同速度的流云。清晨和黄昏呈金色，白天呈白色，夜间呈蓝灰色。多云和雷雨时云层加厚变暗。晴天有缓慢明暗变化的斜射光，晴夜有闪烁星光。雨天有斜雨和沿玻璃下滑的水滴，雷雨还会短暂照亮天空和室内。雪花分远近两层随风飘落。用 `POST /environment` 发送 `{"sky_mode":"sunset","weather":"rainy"}` 即可预览。壁纸关闭、暂停或因全屏遮挡、休眠自动暂停时，动画停止。

## 2. Grok Bot 自动监听

菜单栏「自动监听本地 Grok Bot」默认开启。应用每 1.5 秒检查一次：

```text
~/Library/Application Support/Grok Bot/sand-client-persistence
```

它只读取该目录及其直接子文件的修改时间，不读取文件内容。

1. 检测到第一次变化：切换到 `thinking`。
2. 之后仍有变化，且距第一次变化超过 3.5 秒：切换到 `working`。
3. 超过 7 秒没有新变化后，按本轮首次和末次检测到写入之间的时间判断。少于 12 秒直接回到 `idle`，达到 12 秒则播放一次 `celebrate` 再回到 `idle`。静默时间不计入工作时长。

通过菜单切换壁纸动作或发送有效的非 `stretch` 壁纸事件后，自动监听会暂停触发 25 秒。

这种监听无法区分是哪个 Bot，也无法判断任务是成功、失败还是只刷新了缓存。切换会话或写入缓存也可能触发动作。需要准确联动时，让 Codex、Claude Code 或 YunFun 在任务开始、执行工具、完成或报错时直接调用 `POST /event`。同一个 `/event` 会同时发送给壁纸和桌宠。

## 3. 插件与接口

### 本地 HTTP API

接口只监听本机 `127.0.0.1:4789`，应用运行时才可用。POST 请求使用 JSON。带浏览器 `Origin` 请求头的请求会被拒绝（403）。下面的 `--noproxy '*'` 让请求直接访问本机，不经过代理。

```bash
# 查看壁纸状态；/health 和 /state 返回相同内容
curl --noproxy '*' -s http://127.0.0.1:4789/status

# 切换动作
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/event \
  -H 'Content-Type: application/json' \
  -d '{"state":"thinking","agent":"codex"}'

curl --noproxy '*' -s -X POST http://127.0.0.1:4789/event \
  -H 'Content-Type: application/json' \
  -d '{"state":"working","agent":"codex"}'

# 任务完成：欢呼一次后回到待机
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/event \
  -H 'Content-Type: application/json' \
  -d '{"event":"done","agent":"codex"}'

# 回到待机
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/event \
  -H 'Content-Type: application/json' \
  -d '{"state":"idle","agent":"codex"}'

# 白天、雷雨、暖色灯光；可以只传其中一个字段
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/environment \
  -H 'Content-Type: application/json' \
  -d '{"sky_mode":"day","weather":"thunderstorm","interior_lighting":"warm_lamps"}'

# 恢复自动环境
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/environment \
  -H 'Content-Type: application/json' \
  -d '{"sky_mode":"auto","weather":"auto","interior_lighting":"auto"}'

# 查看桌宠
curl --noproxy '*' -s http://127.0.0.1:4789/pet

# 开启桌宠，设为中等大小并跟随鼠标
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/pet \
  -H 'Content-Type: application/json' \
  -d '{"enabled":true,"size":"medium","movementMode":"follow","clickThrough":false}'

# 指定桌宠蹲下
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/pet \
  -H 'Content-Type: application/json' \
  -d '{"state":"crouch"}'

# 恢复桌宠自动响应
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/pet \
  -H 'Content-Type: application/json' \
  -d '{"state":"auto"}'

# 模拟点击桌宠，随机触发一个动作
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/pet \
  -H 'Content-Type: application/json' \
  -d '{"click":true}'

# 关闭桌宠
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/pet \
  -H 'Content-Type: application/json' \
  -d '{"enabled":false}'
```

**动作参数**

- 经典壁纸支持 `waking`、`idle`、`listening`、`thinking`、`searching`、`loading`、`working`、`writing`、`celebrate`。
- 新版分层壁纸有 5 个动作：`idle`、`working`、`thinking`、`stretch`、`celebrate`。`listening`、`searching`、`loading`、`writing`、`waking` 都映射为打字。
- `/event` 还支持别名，例如 `start` → 工作，`done` / `completed` → 欢呼，`error` / `stopped` → 待机。没有单独的报错动画。
- 桌宠专有动作：`speaking`（说话）、`crouch`（蹲下）、`walk_cycle`（走路）。建议通过 `/pet` 发送这些动作。
- `/pet` 的 `size` 可选 `small`、`medium`、`large`、`xl`；`movementMode` 可选 `follow`、`roam`、`stay`。`resetPosition: true` 可重置位置。桌宠关闭时，发送 `state` 或 `click` 也会把它打开。
- `/event` 返回成功只表示请求已被接受。分层动画要等下一帧准备好才切换，欢呼动画会播放完。直接推送的工作或思考状态不会自行超时，任务结束时请发送 `done` 或 `idle`。

**其他接口**

```bash
# 列出壁纸包
curl --noproxy '*' -s http://127.0.0.1:4789/packs

# 切换到已安装的自定义壁纸包
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/packs/activate \
  -H 'Content-Type: application/json' \
  -d '{"slug":"cyber_study"}'

# 切回应用内置的默认壁纸
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/packs/activate \
  -H 'Content-Type: application/json' \
  -d '{"slug":"office_2k_v1","path":"/Users/mint/workspace/grok-wallpaper/release/AgentLiveWallpaper.app/Contents/Resources/packs/office_2k_v1"}'

# 切换经典模式；改为 true 恢复分层模式
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/mode \
  -H 'Content-Type: application/json' \
  -d '{"layered":false}'

# 设置背景音乐音量
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/bgm \
  -H 'Content-Type: application/json' \
  -d '{"action":"set_volume","volume":0.4}'
```

双模式壁纸包沿用模式偏好，纯分层包自动使用分层。`/packs/activate` 只接受已安装目录、应用内置目录或仓库 `packs/` 下的包；其他位置的文件夹请用菜单栏加载。`POST /snapshot` 仅在应用以 `--layered-diagnostics` 启动时可用。

### MCP Server 配置

MCP 服务需要 Node.js 18 或更高版本，只使用 Node 自带模块，不需要 `npm install`。先启动壁纸应用。MCP 必须和壁纸运行在同一台 Mac 上。

仓库里的 `plugin/mcp.json` 已使用这台 Mac 上的 `/opt/homebrew/bin/node` 和 MCP 脚本的绝对路径，可直接合并到客户端配置。修改插件后，重启对应客户端以加载新的 MCP 服务。其他电脑请用 `which node` 查询后替换路径。

**Cursor**：合并到项目的 `.cursor/mcp.json` 或全局 `~/.cursor/mcp.json`。

```json
{
  "mcpServers": {
    "agent-live-wallpaper": {
      "command": "/opt/homebrew/bin/node",
      "args": ["/Users/mint/workspace/grok-wallpaper/plugin/mcp-server/index.mjs"],
      "env": {
        "AGENT_WALLPAPER_URL": "http://127.0.0.1:4789"
      }
    }
  }
}
```

**Claude Desktop**：把上面完全相同的 JSON 合并到 `~/Library/Application Support/Claude/claude_desktop_config.json`，然后重启 Claude Desktop。

**Claude Code**：把相同的 JSON 合并到项目根目录的 `.mcp.json`。

**Codex / Codex Astra**：在 `~/.codex/config.toml` 中追加：

```toml
[mcp_servers.agent-live-wallpaper]
command = "/opt/homebrew/bin/node"
args = ["/Users/mint/workspace/grok-wallpaper/plugin/mcp-server/index.mjs"]

[mcp_servers.agent-live-wallpaper.env]
AGENT_WALLPAPER_URL = "http://127.0.0.1:4789"
```

配置后重启对应客户端。检查期间，这台 Mac 的常用 Cursor、Claude 和 Codex 配置中没有发现已配置的该 MCP 服务，需要自行添加。

**可用工具**

| 工具 | 用途 | 参数示例 |
| --- | --- | --- |
| `get_status` | 查询当前壁纸状态（`GET /status`） | `{}` |
| `wallpaper_set_state` | 切换动作，同时影响壁纸和桌宠；支持 `stretch` 伸懒腰 | `{"state":"stretch","agent":"codex"}` |
| `wallpaper_set_environment` | 修改昼夜、天气、灯光 | `{"weather":"snowy","sky_mode":"night"}` |
| `wallpaper_list_packs` | 列出壁纸包，桌宠包通过 `control_pet` 查询 | `{}` |
| `wallpaper_validate_pack` | 只校验素材包，不安装、不切换 | `{"pack_dir":"/Users/mint/Wallpapers/cyber_study"}` |
| `wallpaper_install_pack` | 校验、安装并启用壁纸包 | `{"pack_dir":"/Users/mint/Wallpapers/cyber_study","slug":"cyber_study","activate":true}` |
| `wallpaper_control_bgm` | 控制背景音乐 | `{"action":"load","path":"/Users/mint/Music/example.mp3","volume":0.4}` |
| `control_pet` | 不传参数时查询桌宠；传参数时控制桌宠 | `{"enabled":true,"size":"medium","movementMode":"follow"}` |
| `set_mode` | 切换分层或经典模式 | `{"mode":"layered"}` 或 `{"mode":"classic"}` |
| `set_wallpaper_enabled` | 独立开启或关闭动态壁纸 | `{"enabled":false}` |
| `set_audio_enabled` | 开启或关闭打字、欢呼动作音效 | `{"enabled":true}` |

`control_pet` 支持：

- `enabled`：开启或关闭桌宠。
- `pack`：切换桌宠包，例如 `cyber_pet`。
- `size`：`small`、`medium`、`large`、`xl`。也可用 `width` 传对应宽度 `220`、`300`、`380`、`460`；当前应用只支持这四档，`size` 和 `width` 二选一。
- `movementMode`：`stay`、`follow`、`roam`。
- `clickThrough`：是否让鼠标穿透。
- `click: true` 或 `poke: true`：模拟点击，随机触发一个动作，包括蹲下。
- `state`：`idle`、`walk_cycle`、`crouch`、`thinking`、`working`、`speaking`、`celebrating`，或 `auto` 恢复自动响应。
- `direction`：`left` / `right`；`resetPosition: true` 重置位置。

`set_wallpaper_enabled`、`set_audio_enabled` 和分层模式的 `stretch` 已支持。若旧进程返回 HTTP 404，请检查是否已重启到新版本。

自检命令：

```bash
cd /Users/mint/workspace/grok-wallpaper
/opt/homebrew/bin/node plugin/mcp-server/smoke-test.mjs
```

这个自检使用模拟 HTTP 服务和临时目录，不会控制正在运行的壁纸。

### 已安装的 Codex Astra 和 Claude Code 自动 Hook

这台 Mac 已安装以下本地 Hook，不消耗模型 Token。脚本只发送状态，不读取或上传 Hook 输入中的对话内容。它在后台发送请求后立即退出，退出码始终为 0；请求最多等待 0.5 秒，壁纸没开时也不会影响 Agent。

脚本位置：`/Users/mint/workspace/grok-wallpaper/plugin/hooks/push-state.sh`（已设置可执行权限）。

| 事件 | 状态 | 配置文件 |
| --- | --- | --- |
| `UserPromptSubmit`：提交消息 | `thinking` | Claude Code：`~/.claude/settings.json`；Codex：`~/.codex/hooks.json` |
| `PreToolUse`：调用工具前 | `working` | 同上 |
| `Stop`：本轮结束 | `celebrate` | 同上 |

Claude Code 调用示例：

```bash
/Users/mint/workspace/grok-wallpaper/plugin/hooks/push-state.sh thinking claude-code
```

Codex 使用相同脚本，第二个参数为 `codex-astra`。脚本支持 `working`、`thinking`、`celebrate`、`idle`、`error`、`stretch`；`error` 在应用中显示为待机。

- Claude Code 原有设置已保留，备份在 `~/.claude/settings.json.bak`。`~/.claude/settings.local.json` 中原有的启动 Hook 未改动。新开 Claude Code 会话即可加载。
- Codex CLI 0.177.4 支持并默认启用 `~/.codex/hooks.json`。原有条目已保留，备份在 `~/.codex/hooks.json.bak`。
- Codex 原来的 `~/.codex/config.toml` 已有一个 `notify` 命令，用于通知 Codex Computer Use，因此没有替换它。该文件也备份到了 `~/.codex/config.toml.bak`。
- **Codex 还需要用户信任新增的 Hook**：安装后 Codex 已识别这三个 Hook，但状态为 `untrusted`。在 Codex 中运行 `/hooks`，信任这三个壁纸 Hook 后才会自动执行。
- `Stop` 表示本轮结束，不保证任务在业务上完全成功。当前没有安装取消或报错时的自动 Hook；需要时手动运行脚本并传入 `idle` 或 `error`。
- 如需停用，只删除上述两个配置文件中调用 `push-state.sh` 的条目即可。不要直接恢复整个备份，以免丢失之后修改的其他设置。

**YunFun**：如果 YunFun 运行在这台 Mac 上并支持 stdio MCP，按 Cursor 的 JSON 添加相同的 `command`、`args` 和 `env`。如果它支持生命周期回调，在开始时发送 `thinking`，调用工具时发送 `working`，完成时发送 `done`，失败或取消时发送 `idle`。Python 示例：

```python
import json
import urllib.request

def wallpaper_event(state, agent="yunfun"):
    body = json.dumps({"event": state, "agent": agent}).encode()
    req = urllib.request.Request(
        "http://127.0.0.1:4789/event",
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(req, timeout=1) as response:
            return json.load(response)
    except OSError:
        return None  # 壁纸未运行时不影响任务

wallpaper_event("working")
```

YunFun 如果运行在远程服务器或云端，`127.0.0.1` 指的是它自己所在的机器，无法直接控制这台 Mac。此时需要让本机的 YunFun 执行端发送请求。

## 一键安装 Cursor / Grok Bot 插件（发命令+图片全自动自定义）

在仓库根目录运行：

```bash
bash plugin/install-plugin.sh --register-mcp
```

安装完成后：

1. 打开 Cursor，发送 `/customize-wallpaper` 并附上角色图。可选房间风格和包名。Agent 会生成 5 段 3:4 绿幕桌前视频，调用 `matte_chroma_video` 做纯色键抠像和 1:1 无缝循环，再调用 `encode_and_install_pack` 编码、写入 `pack.json`、安装到 `~/Library/Application Support/AgentLiveWallpaper/packs/<slug>/` 并热激活。
2. 发送 `/customize-pet` 并附上角色图，可选择只做 7 个基础动作或完整 23 段。持续动作按 `enter → loop → exit` 拆开：进入定格、保持循环、退出收起。安装位置是 `~/Library/Application Support/AgentLiveWallpaper/pet-packs/<slug>/`，然后通过桌宠接口热切换。
3. 发送 `/wallpaper-control` 加上自然语言，例如“改成雨夜”或“桌宠改成中号并跟随鼠标”。

插件文件：

- `.cursor-plugin/plugin.json`：Cursor 插件清单
- `.mcp.json` 与 `plugin/mcp.json`：stdio MCP 配置
- `plugin/mcp-server/start.sh`：自动查找 Node
- `plugin/scripts/matte-chroma.py`：纯色键抠像
- `plugin/scripts/encode-alpha.swift`：透明 HEVC 编码
- `plugin/commands/`：三个斜杠命令
- `plugin/skills/create-wallpaper-pack/` 与 `plugin/skills/create-pet-pack/`

不带 `--register-mcp` 时只安装技能和命令，并打印 MCP 配置，不改 `~/.cursor/mcp.json`。

## 4. 自定义生成素材包

把一张角色图和一句场景描述交给支持生图、生视频的 Agent，并让它阅读 [create-wallpaper-pack/SKILL.md](../plugin/skills/create-wallpaper-pack/SKILL.md)：

> 请阅读 /Users/mint/workspace/grok-wallpaper/docs/USAGE.md 和 plugin/skills/create-wallpaper-pack/SKILL.md，用这张角色图生成一个有落地窗的赛博书房壁纸包，保存到仓库外的目录，完成后安装并启用。

生成画面仍取决于 Agent 自己的生图和生视频工具。抠像、三段拆分、编码、安装和热切换由插件自带的 `matte_chroma_video` 与 `encode_and_install_pack` 完成。

### 当前有效的目录结构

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
      typing_loop.m4a
      cheer_clap.m4a
  clips/                   # 可选，兼容经典模式
    idle.mp4
    waking.mp4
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

- 房间、窗外景色、蒙版、光照图和经典视频使用 2560×1440。
- 新版人物视频使用 3:4 紧构图，尺寸为 **1248×1664、24 fps**。包含 `layered/` 的壁纸包需要五段透明视频、房间图、窗户蒙版和两张光照图齐全。
- `layered/audio/typing_loop.m4a` 和 `layered/audio/cheer_clap.m4a` 是可选音效。
- `layered_lights_on_add.png` 是开灯时叠加的暖光，不需要加光的地方用黑色；`layered_lights_off_mul.png` 是关灯时的乘法图，不变暗的地方用白色。两张图都要与房间对齐。
- 纯分层包只需两个 JSON 文件和完整的 `layered/`。保留两份 JSON 中一致的状态名、`idle` 和各状态的 `loopable`。`clipsDir` 和状态的 `file` 可省略，也可保留原有路径。无需经典蒙版和经典光照图。可选的 `skies/` 若提供，应包含上面四张图。纯分层包自动启用分层，隐藏经典切换项，`POST /mode` 请求经典模式会返回错误。若同时提供经典视频，请补齐所有状态的 MP4。
- 完整的 `pack.json` 和 `STATE_MACHINE.json` 示例见上述 Skill 的 Step 4。`neutral/hub_idle.png` 和 `neutral/hub_work.png` 只是生成时的参考图，运行时不需要。
- 包内只能放普通文件和目录，不要使用符号链接。

### 零抠图构图规范

1. 先生成完整的无人房间。左右两侧放边缘平直的窗户，中间留一整面实墙。人物、桌椅和所有动作都放在实墙前。
2. 窗户蒙版只标记建筑玻璃。排除窗框、窗帘和固定家具，不要沿人物头发或身体挖洞。
3. 蒙版保存为 RGBA PNG：玻璃为白色且 alpha=255，其余区域 alpha=0，边缘羽化约 1–2 像素。应用使用的是 alpha 通道，不是灰度值。
4. 人物单独在纯绿或纯蓝背景上生成。固定机位、画布和桌椅位置。所有动作从同一个待机姿势开始，并回到同一个姿势；重复的首尾帧只删除一次。
5. 逐帧去除纯色背景和边缘溢色，在深色、浅色和棋盘格背景上检查。切换昼夜、天气和灯光，确认窗户里没有人物残影。

默认在 2560×1440 房间中居中等比放置，人物画布最大为 2560×1340。1248×1664 素材显示为约 1005×1340。可在 `pack.json` 顶层任选一种写法，所有动作共享位置。坐标以房间左上角为原点，向右、向下递增，按房间宽高归一化。

- `"layered":{"placement":{"x":0.55,"y":0.5,"scale":0.9}}` 指定中心和相对默认尺寸的缩放倍数（大于 0，最大 4）。放大或靠边可能裁切。
- `"layered":{"characterRect":{"x":0.25,"y":0.1,"width":0.5,"height":0.85}}` 指定房间内的左上角和宽高，人物在框内等比居中。两个字段名可互换。
- `GET /status` 的 `characterRect` 为渲染后画布的像素边界，原点在左下角。`classic_available` 表示是否有完整经典视频。

### 编码透明 HEVC .mov

把普通的直通 alpha RGBA PNG 放在仓库外的目录中，例如 `~/Wallpapers/cyber_study_frames/desk_idle_loop/frame_0000.png`。每个子目录对应一个状态，目录名就是输出视频名。

```bash
cd /Users/mint/workspace/grok-wallpaper

# 只检查 PNG
swift -O scripts/encode-alpha.swift ~/Wallpapers/cyber_study_frames --audit-png

# 编码到自定义壁纸包
swift -O scripts/encode-alpha.swift ~/Wallpapers/cyber_study_frames \
  --output-dir ~/Wallpapers/cyber_study/layered

# 检查已编码的视频
swift -O scripts/encode-alpha.swift ~/Wallpapers/cyber_study_frames \
  --output-dir ~/Wallpapers/cyber_study/layered --verify-only
```

编码和 `--verify-only` 都必须指定 `--output-dir`，没有默认输出目录。脚本会自动发现所有状态目录，包括 `desk_stretch` 和自定义名称，按数字顺序读取全部 `frame_<数字>.png`，保留原始尺寸并以 24 fps 编码。支持 1248×1664、1280×720、2560×1440、720×1280 及其他偶数尺寸。同一段视频内所有帧的尺寸必须一致。

也可以直接传入单个状态目录，或使用 `--state desk_stretch` 只处理一个状态。`--desk-only` 只处理 `desk_*`。旧的 `png_sequences/` 和 `--2k` 对应的 `png_sequences_2k/` 输入结构仍然支持。

脚本会自动做一次预乘，并逐帧检查输出的 HEVC 透明视频。已有文件默认不会覆盖，需要明确添加 `--overwrite`。写入内置默认包或应用包内还需要额外添加 `--allow-default-output`。

普通 H.264 MP4 不能保存透明通道。如果已安装 FFmpeg，也可以用它生成经典兼容视频：

```bash
ffmpeg -y -i input.mp4 \
  -vf "scale=2560:1440:force_original_aspect_ratio=increase:flags=lanczos,crop=2560:1440,fps=24" \
  -c:v libx264 -pix_fmt yuv420p -crf 18 -movflags +faststart -an \
  ~/Wallpapers/cyber_study/clips/idle.mp4
```

这台 Mac 当前没有安装 FFmpeg 或 ffprobe。MCP 安装时会使用 macOS 原生的 AVFoundation 和 ImageIO 校验：逐帧解码视频、检查透明视频的 alpha 通道、解码图片，并检查已提供的动作音效。损坏、缺少文件或没有透明通道的分层素材会在安装前被拒绝。首次校验需要 Xcode Command Line Tools 编译一个小型辅助程序，之后会缓存到 `~/Library/Caches/AgentLiveWallpaper/`。

### 安装与切换

让 Agent 调用 `wallpaper_install_pack`：

```json
{
  "pack_dir": "/Users/mint/Wallpapers/cyber_study",
  "slug": "cyber_study",
  "activate": true
}
```

素材包会复制到 `~/Library/Application Support/AgentLiveWallpaper/packs/cyber_study/`，无需重启即可切换，应用会记住上次使用的自定义包。同名包默认不会覆盖；确认要替换时才加 `"overwrite": true`。

也可以直接用菜单栏「加载自定义壁纸包...」选择文件夹。修改已加载的素材后，需要重新加载该包。

### 自定义桌宠

将七段同尺寸的 9:16 透明 HEVC MOV 直接放在以下目录，无需 JSON。目录名用 1–64 位小写字母、数字、短横线或下划线，以字母或数字开头。内置名称 `desktop_pet_v1` 保留。

```text
~/Library/Application Support/AgentLiveWallpaper/pet-packs/cyber_pet/
  idle.mov
  walk_cycle.mov
  crouch.mov
  thinking.mov
  working.mov
  speaking.mov
  celebrating.mov
```

现有桌宠素材是 720×1280、24 fps、每段 120 帧（5 秒）的透明 HEVC MOV。窗口固定为 9:16，走路素材应朝向右方，向左时由应用镜像。播放器在约 4 秒时准备下一段，建议保持 5 秒。

可以用上面的编码器生成桌宠视频，再通过 MCP 校验：

```json
{"pack_dir":"/Users/mint/Wallpapers/cyber_pet","type":"desktop_pet"}
```

用 `wallpaper_validate_pack` 完整校验后，打开「桌宠设置 → 桌宠包」即可切换。也可用 MCP `control_pet` 或下面的接口。查询结果中 `packs` 是发现的目录名，`pack` 是当前选择。选择时检查七段视频的格式和首帧，失败会报错并保留原桌宠。切换后记住选择，桌宠关闭时不会自动打开。切回内置包使用 `desktop_pet_v1`。

```bash
curl --noproxy '*' -s http://127.0.0.1:4789/pet
curl --noproxy '*' -s http://127.0.0.1:4789/pet -H 'Content-Type: application/json' -d '{"pack":"cyber_pet"}'
```

### 目前需要手动处理或等待补齐的地方

| 项目 | 当前情况 |
| --- | --- |
| 自定义壁纸安装与切换 | 已实测可用。测试使用的是复制现有素材并改名的包，没有重新调用 AI 生成整套素材。 |
| 自定义编码输出位置 | 已支持，必须指定 `--output-dir`。 |
| 3:4 高清素材、伸懒腰、动作音效 | 内置分层包包含五段人物视频和两段可选音效。 |
| 自定义桌宠 | 放入 `pet-packs/` 后通过菜单或接口切换。 |
| 分层素材安装校验 | MCP 已在安装前使用 macOS 原生工具校验分层视频、透明通道、图片和可选音效。菜单栏直接加载外部文件夹不经过 MCP 校验。 |
| 光照与人物位置 | 可调整人物位置。部分灯光位置仍按办公室构图计算，请预览新场景。 |
| 打包发布 | `scripts/build-app.sh` 和 `scripts/package-release-pack.sh` 只打包固定的默认素材。自定义壁纸请用 MCP 安装。 |

## 5. 独立控制壁纸和动作音效

- 菜单栏新增「关闭动态壁纸 / Live Wallpaper」。关闭后隐藏壁纸并停止壁纸渲染、背景音乐和动作音效，桌宠可以继续使用。对应接口为 `POST /wallpaper`，请求体为 `{"enabled":false}`；改为 `true` 可重新开启。
- 新增「分层动作音效（打字、欢呼）」，默认关闭。对应接口为 `POST /audio`，请求体为 `{"enabled":true}`。

关闭或开启壁纸的示例：

```bash
curl --noproxy '*' -s -X POST http://127.0.0.1:4789/wallpaper \
  -H 'Content-Type: application/json' \
  -d '{"enabled":false}'

curl --noproxy '*' -s -X POST http://127.0.0.1:4789/wallpaper \
  -H 'Content-Type: application/json' \
  -d '{"enabled":true}'
```
