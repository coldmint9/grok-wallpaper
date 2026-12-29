![庆祝 Grok 4.8 诞生，角色轻托点着蜡烛的生日蛋糕](docs/grok-4.8-banner.png)

# Grok Wallpaper

**让 Mac 桌面跟着 AI Agent 一起工作。** Agent 开始思考，窗边的角色就停下打字。等任务执行完，她会拍手庆祝。想保留自己的壁纸？也可以让她以桌宠的形式留在窗口旁。

**目前仅支持 macOS（Apple Silicon / macOS 13+） · macOS only**　 [桌宠模式](#桌宠模式) · [壁纸模式](#壁纸模式) · [天气系统](#天气系统) · [安装](#安装与启动) · [接入 Agent](#接入-agent) · [English](#english)

![分层壁纸动画，依次展示晴天打字、雨夜思考和黄昏庆祝](docs/assets/wallpaper.webp)

*晴天打字 → 雨夜思考 → 黄昏庆祝。动图用应用的 Metal 渲染器和角色视频导出，依次演示三组设置。*

> **素材说明**　本仓库的 [packs/](packs/) 包含全部默认素材：经典 2K 壁纸、分层角色、窗景、音效和 23 段桌宠动画。克隆仓库后即可直接构建。[v0.1.0 下载包](https://github.com/coldmint9/grok-wallpaper/releases/tag/v0.1.0)仅包含旧的经典 2K 壁纸。

## 桌宠模式

在菜单栏勾选「桌宠模式（桌面悬浮）」，角色就会出现在应用窗口前。关掉「动态壁纸」后，桌宠仍会响应点击和 Agent 事件。写代码时可以把她留在屏幕边缘，需要操作下方窗口时，打开「桌宠设置 → 穿透模式」即可。

| 跟随鼠标 | 工作时记笔记 | 靠在屏幕边缘 | 完成后欢呼 |
| :---: | :---: | :---: | :---: |
| ![桌宠迈步行走](docs/assets/pet-walk.webp) | ![桌宠捧着笔记本书写](docs/assets/pet-notes.webp) | ![桌宠侧身靠墙](docs/assets/pet-lean.webp) | ![桌宠举手欢呼](docs/assets/pet-cheer.webp) |

> 🥚 **小彩蛋**　下次逛 [X.com](https://x.com/) 时，记得带上她。刷到喜欢的帖子，点个赞，再偷偷看她一眼。
>
> 开启桌宠并授予应用 macOS「辅助功能」权限后，无需安装浏览器扩展即可联动。

以上动图取自桌宠实际播放的透明视频。关闭穿透模式后，可以试试这几种互动。

- **单击或拖动**　单击会随机触发一个动作。把她拖到屏幕左右边缘，她会靠墙休息；拖到屏幕底部的 Dock 附近，她会坐下。拖离后，她会站起来。
- **选择移动方式**　在「桌宠设置 → 移动模式」中选择原地待机、跟随鼠标或自由漫游。跟随时，她会转向鼠标所在的一侧，走近后停下。
- **调整大小和动作**　窗口宽度有 220、300、380、460 pt 四档。「手动测试」可以预览阅读、记笔记等动作，选「恢复自动」后重新跟随 Agent。

## 壁纸模式

壁纸铺在桌面图标下方，点击和拖动会落到原来的文件或窗口上。应用只在菜单栏显示。打开「切换动作状态」就能预览角色动作，无需先连接 Agent。

| 白天 · 自然光 | 深夜 · 室内暖光 |
| :---: | :---: |
| [![白天，阳光穿过办公室落地窗](docs/assets/showcase-idle-day.jpg)](docs/assets/showcase-idle-day.jpg) | [![夜晚，窗外城市变暗，暖光照亮人物和桌面](docs/assets/showcase-idle-night.jpg)](docs/assets/showcase-idle-night.jpg) |

**经典 2K** 使用 2560 × 1440 视频，包含唤醒、待机、倾听、思考、搜索、加载、工作、写作和庆祝九种状态。默认 24 fps，预先生成对应视频后可在菜单栏切换到 30、60 或 120 fps。

**分层模式** 把房间、窗景和透明人物分开绘制。人物使用 1248 × 1664、24 fps 的透明视频。切换天气时，正在进行的打字动作可以继续。勾选「透明角色图层」启用分层，取消勾选即可回到经典模式。桌宠开关独立于这两种壁纸。

## 天气系统

想在白天看一场雷雨，又不想让屋里变暗？把「昼夜天际线」固定为白天，「窗外天气」选雷阵雨，再把「室内灯光」调成暖光。之后只改天气，时间和灯光设置都会保留。

| 晴天 · 流云和阳光 | 多云 · 云层变厚 | 晴夜 · 星空 |
| :---: | :---: | :---: |
| ![晴天，白云掠过蓝天](docs/assets/window-sunny.jpg) | ![多云，云层遮住阳光](docs/assets/window-cloudy.jpg) | ![晴夜，星光映在城市上空](docs/assets/window-clear-night.jpg) |
| **下雨 · 斜雨和水滴** | **雷雨 · 闪电照亮窗外** | **下雪 · 远近两层雪花** |
| ![雨丝斜落在落地窗外](docs/assets/window-rainy.jpg) | ![雷雨中，冷光照亮玻璃和房间](docs/assets/window-thunderstorm.jpg) | ![大小不同的雪花飘过窗外](docs/assets/window-snowy.jpg) |

应用用 Metal 把云、雨雪和星光限制在窗玻璃范围内。雨滴沿着玻璃往下滑，雷雨时闪电会短暂照亮室内。晴夜由「深夜」和「晴天」组合得到。

**自动模式** 会按 Mac 本地时间切换天色。天气服务通过 GeoJS 按 IP 估算大致位置并缓存，约每 30 分钟向 [Open-Meteo](https://open-meteo.com/) 查询一次天气。网络不可用时会保留上次的天气，也可以从菜单手动选择。

## 安装与启动

准备一台运行 macOS 13 或更高版本的 Apple Silicon Mac，安装 Xcode Command Line Tools（`xcode-select --install`），再运行以下命令。所有默认素材已随仓库提供。

```bash
git clone https://github.com/coldmint9/grok-wallpaper.git
cd grok-wallpaper
bash scripts/build-app.sh
```

脚本会构建并启动 `release/AgentLiveWallpaper.app`。点击屏幕顶部菜单栏的电视图标，可切换动作、暂停壁纸、调节环境或导入本地背景音乐。

## 一键安装 Cursor / Grok Bot 插件（发命令+图片全自动自定义）

安装后，在 Cursor 或 Grok Bot 里发送 `/customize-character`，并附上一张角色图，可一次生成、验收并激活同一角色的分层动态壁纸和桌宠。也可以只发送 `/customize-wallpaper` 或 `/customize-pet`，并附上一张角色图，Agent 会自动完成生成、纯绿幕抠像、无缝循环或 `enter → loop → exit` 三段拆分、逐帧 Alpha 检查、透明 HEVC `.mov` 编码、安装和热切换。`/wallpaper-control` 用来用自然语言控制壁纸、天气、灯光和桌宠。

```bash
bash plugin/install-plugin.sh --register-mcp
```

脚本会把技能装到 `~/.cursor/skills/`，把斜杠命令装到 `~/.cursor/commands/`（如果存在 `~/.claude`，也会装到 `~/.claude/commands/`），并把 MCP 服务注册到 `~/.cursor/mcp.json`。合并前会备份已有配置，不会清掉其他 MCP 服务。MCP 通过 `plugin/mcp-server/start.sh` 启动，自动寻找 `node`，不写死用户目录。

MCP 现在有 13 个工具。新增的 `matte_chroma_video` 负责纯色键抠像和循环拆分，`encode_and_install_pack` 负责编码、校验、安装到 `~/Library/Application Support/AgentLiveWallpaper/` 并热激活。目前仅支持 macOS。

## 接入 Agent

应用运行后，本地接口监听 `127.0.0.1:4789`。先查询状态，再试着让角色开始工作、切换到雨夜，最后发出完成事件。

```bash
base=http://127.0.0.1:4789
curl --noproxy '*' -s "$base/status"

curl --noproxy '*' -s "$base/event" -H 'Content-Type: application/json' \
  -d '{"state":"working","agent":"my-agent"}'

curl --noproxy '*' -s "$base/environment" -H 'Content-Type: application/json' \
  -d '{"sky_mode":"night","weather":"rainy","interior_lighting":"warm_lamps"}'

curl --noproxy '*' -s "$base/event" -H 'Content-Type: application/json' \
  -d '{"state":"celebrate","agent":"my-agent"}'
```

<details>
<summary>环境参数与恢复自动模式</summary>

`POST /environment` 可以只传一个字段，其余设置保持不变。

| 菜单 | 参数 | 可选值 |
| --- | --- | --- |
| 昼夜天际线 | `sky_mode` | `auto`, `dawn`, `day`, `sunset`, `night`, `off` |
| 窗外天气 | `weather` | `auto`, `sunny`, `cloudy`, `rainy`, `thunderstorm`, `snowy` |
| 室内灯光 | `interior_lighting` | `auto`, `natural`, `warm_lamps`, `dim_focus`, `off` |

```bash
curl --noproxy '*' -s http://127.0.0.1:4789/environment \
  -H 'Content-Type: application/json' \
  -d '{"sky_mode":"auto","weather":"auto","interior_lighting":"auto"}'
```

</details>

<details>
<summary>MCP、自定义素材与联动</summary>

安装 Node.js 18 或更高版本，启动壁纸应用，再将 [plugin/mcp.json](plugin/mcp.json) 中的配置合并到客户端。若客户端不支持工作区变量，请将 `args` 改为本机脚本的绝对路径。

```json
{
  "mcpServers": {
    "agent-live-wallpaper": {
      "command": "node",
      "args": ["/absolute/path/to/grok-wallpaper/plugin/mcp-server/index.mjs"],
      "env": { "AGENT_WALLPAPER_URL": "http://127.0.0.1:4789" }
    }
  }
}
```

MCP 可以切换动作、设置环境、列出和安装壁纸包、控制音乐。要制作自己的场景，把一张角色图和场景描述交给支持图片和视频生成的 Agent，让它按 [自定义壁纸指南](plugin/skills/create-wallpaper-pack/SKILL.md) 制作素材包。

当前版本共有 13 个 MCP 工具，还包括状态查询、桌宠控制、模式切换、壁纸开关、动作音效开关和素材包校验。具体接口和素材目录见 `docs/USAGE.md`。

- 通过 `GET /pet` 查询桌宠，向 `POST /pet` 发送 `{"enabled":true,"movementMode":"follow"}` 开启跟随，再向 `POST /wallpaper` 发送 `{"enabled":false}` 只保留桌宠。
- 通过 `plugin/hooks/push-state.sh` 将 Claude Code 或 Codex 的提交消息、调用工具和本轮结束事件映射为 `thinking`、`working` 和 `celebrate`。本轮结束不一定代表任务成功。
- 开启「自动监听本地 Grok Bot」后，应用根据本地目录的修改时间推测活动，不读取会话内容。需要准确区分工作和完成时，可直接发送 `POST /event`。
- X.com 联动默认无需浏览器扩展。在「系统设置 → 隐私与安全性 → 辅助功能」中允许 AgentLiveWallpaper 后，应用会识别 Chrome、Safari、Edge 等浏览器窗口当前是否打开 x.com 或 twitter.com，并识别点赞、转发、收藏和发帖。桌宠会先拿出手机，持续浏览循环，离开 X 后收起手机；浏览 X 期间，本地 Grok Bot 的活动不会打断这些动作。离开后恢复到当前的 Agent 状态。未授予辅助功能权限时，可以安装下面的可选扩展。
- 可选的 `plugin/x-pet-bridge/` 扩展会在打开或切回 x.com 时立即发送浏览事件，页面可见期间每 4 秒保持联动，并把点赞、转发、收藏、发帖、输入、滚动及离开页面的事件发到本机 `POST /x-interaction`。请求体只需要 `event`，例如 `{"event":"like"}`。`scroll`、`compose`、`browse` 会让她低头刷 X；`like`、`bookmark`、`retweet`、`post`、`reply` 会触发点赞反应；`leave` 让她收起手机，恢复到当前状态。持续动作使用 `<动作>_enter.mov`、`<动作>_loop.mov`、`<动作>_exit.mov`，动作名为 `pet_dock_sit`、`pet_wall_lean`、`pet_working_read`、`pet_working_notes`、`pet_browse_x`；`pet_x_like` 是单段。

</details>

## English

**Grok Wallpaper is a native macOS menu bar app that mirrors your AI agent’s activity.** When the agent starts working, the character types. A completion event triggers a short celebration.

- **[Desktop pet](#桌宠模式)** floats above other windows, even with the live wallpaper off. Click for a random action, drag the character to the Dock to sit, or choose follow, roam or stay. The animations above come from the actual transparent clips.
- **[Live wallpaper](#壁纸模式)** sits behind desktop icons and lets clicks pass through. Classic mode plays nine 2K clips. The layered preview renders the room, character and view separately so the weather can change mid-action.
- **[Weather and lighting](#天气系统)** work independently. Try a rainy night with warm lamps, or let the app follow local time and weather. The weather service estimates location by IP and checks Open-Meteo about every 30 minutes.

> 🥚 **Easter egg**　Take her along next time you browse [X.com](https://x.com/). When you like a post, sneak a glance at her. No browser extension is needed when the app has macOS Accessibility permission. It detects X.com or Twitter and reacts to likes, reposts, bookmarks and posts. The [X Pet Bridge](plugin/x-pet-bridge/README.md) extension is optional.

**Availability.** All default wallpaper and desktop pet assets are included in [packs/](packs/). The older [v0.1.0 download](https://github.com/coldmint9/grok-wallpaper/releases/tag/v0.1.0) contains only the classic 2K pack.

On Apple Silicon with macOS 13 or later, install Xcode Command Line Tools. Run the [build commands](#安装与启动), then use the menu bar TV icon or the [local HTTP API](#接入-agent). For MCP, install Node.js 18+ and adapt [plugin/mcp.json](plugin/mcp.json) to your local checkout.

## 致谢与许可 · Credits and license

庆祝 Grok 4.8 发布。本仓库全部代码，以及所有图片、视频素材，均由 Grok Bot 自动编写、由 Grok 生成。

Celebrating the Grok 4.8 release. The entire repository — all source code, images, and video assets — was written autonomously by Grok Bot and generated by Grok. macOS only.

[MIT](LICENSE) © 2026 coldmint9. The software license does not automatically grant rights to third-party characters, images, or music. Make sure you have permission to distribute any custom assets you share.
