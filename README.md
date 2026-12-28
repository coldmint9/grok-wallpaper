# Grok Wallpaper

**跟随 AI Agent 状态变化的 macOS 原生动态壁纸。**  
**A native macOS live wallpaper that responds to your AI agent.**

[中文](#中文) · [English](#english) · [GitHub](https://github.com/coldmint9/grok-wallpaper)

![16:9 2K panoramic office wallpaper](docs/preview-panoramic.jpg)

![Daylight, sunset, thunderstorm, and snow previews](docs/preview-weather.jpg)

## 中文

角色会随着 Agent 的工作状态切换动作：思考、搜索、工作、写作，以及完成后的庆祝。壁纸位于桌面图标下方，不拦截鼠标，不显示 Dock 图标，所有控制都在顶部菜单栏中完成。

- **原生与低占用**：Swift + AppKit，使用 VideoToolbox 硬件解码和 GPU 合成，以 CPU 占用低于 2% 为设计目标；实际占用取决于设备和设置。全屏应用遮挡或息屏时自动暂停。
- **九种状态**：`waking`、`idle`、`listening`、`thinking`、`searching`、`loading`、`working`、`writing`、`celebrate`。默认素材为 2560×1440、24 fps，双播放器交叉淡化切换。
- **24–120 fps**：菜单栏可选 24、30、60、120 fps。高帧率需要预先插帧，见下文。
- **独立的时间、天气与室内光**：三个环境变量可以自由组合。
- **本地音乐**：导入单曲或文件夹，循环播放并调节音量。
- **一张图生成自定义场景**：通过 MCP + Skill，让任意支持生图和生视频的 Agent 创建新壁纸。

### 安装与构建

需要 macOS 13+ 和 Xcode Command Line Tools（`xcode-select --install`）。

克隆仓库：

```bash
git clone https://github.com/coldmint9/grok-wallpaper.git
cd grok-wallpaper
```

视频文件通过 [GitHub Releases](https://github.com/coldmint9/grok-wallpaper/releases) 分发。下载 `office_2k_v1.wallpaperpack.zip`，在仓库根目录解压：

```bash
unzip -o ~/Downloads/office_2k_v1.wallpaperpack.zip -d packs
```

然后一键编译、打包并启动：

```bash
bash scripts/build-app.sh
```

生成的应用位于 `release/AgentLiveWallpaper.app`。

可选：使用 FFmpeg 预渲染高帧率视频，完成后在菜单栏选择对应帧率：

```bash
bash scripts/bake-fps.sh 60
bash scripts/bake-fps.sh 120
```

### 三个独立的环境变量

| 参数 | 可选值 | 控制内容 |
| --- | --- | --- |
| `sky_mode` | `auto`, `dawn`, `day`, `sunset`, `night` | 时间与窗外天际线；`auto` 跟随 Mac 本地时间 |
| `weather` | `auto`, `sunny`, `cloudy`, `rainy`, `thunderstorm`, `snowy` | 窗外天气与粒子，包括雨滴、雷阵雨和雪；`auto` 跟随当地实时天气 |
| `interior_lighting` | `auto`, `natural`, `warm_lamps`, `dim_focus`, `off` | 室内光线：自动、自然光、暖色台灯、暗调专注光、关闭室内光照效果 |

任意组合都有效，修改其中一个不会改变另外两个。例如白天雷阵雨时打开暖色台灯：

```json
{"sky_mode": "day", "weather": "thunderstorm", "interior_lighting": "warm_lamps"}
```

将上述 JSON 传给 `wallpaper_set_environment`，或发送到 `POST /environment`。可以只传任意一个或几个参数，未传的参数保持不变。实时天气来自 [Open-Meteo](https://open-meteo.com/)。

### 预烘焙室内光照与人物光照

默认壁纸包包含两张与场景对齐的预烘焙光照贴图：

- `lighting/lights_on_add.png`：开灯时的暖色灯光、反射和漫反射，使用 Screen 混合。
- `lighting/lights_off_mul.png`：关灯时的环境阴影，使用 Multiply 混合。

这两张贴图由同一机位生成的开灯和关灯参考图提取，并非基于三维场景的物理光线追踪。人物区域使用平滑的低频光照，减少人物移动时的残影。运行时还会根据时间、天气和室内灯光，独立调整人物的明暗、色温和轮廓光；雷阵雨时，人物轮廓光会与闪电同步。

### 用一张图自定义场景

1. 按下方说明连接 MCP 服务。
2. 将 `plugin/skills/create-wallpaper-pack/` 复制到 Agent 的技能目录，或直接让 Agent 阅读 [SKILL.md](plugin/skills/create-wallpaper-pack/SKILL.md)。
3. 向 Agent 发送一张角色图和一句话，例如：“把这个角色放进一个有落地窗的赛博书房，做成动态壁纸。”

Agent 会使用自己的生图和生视频工具生成双锚点图、四套窗外景色、窗户遮罩和九条视频，最后调用 `wallpaper_install_pack` 安装并切换壁纸。壁纸应用本身不需要模型 API Key。

## English

AgentLiveWallpaper turns your desktop into a scene that follows your AI agent's work. The wallpaper sits below desktop icons and passes mouse clicks through. It has no Dock icon; every control lives in the macOS menu bar.

- **Native and lightweight**: Swift + AppKit with VideoToolbox hardware decoding and GPU compositing, targeting less than 2% CPU usage. Actual usage depends on the device and settings. Playback pauses when the display sleeps or a fullscreen app covers the desktop.
- **Nine agent states**: `waking`, `idle`, `listening`, `thinking`, `searching`, `loading`, `working`, `writing`, and `celebrate`. The default clips are 2560×1440 at 24 fps, with dual-player crossfades.
- **24–120 fps**: Choose 24, 30, 60, or 120 fps from the menu bar. Higher frame rates require pre-rendered interpolated clips.
- **Independent environment controls**: Combine time of day, weather, and interior lighting freely.
- **Local music**: Play individual audio files or folders on repeat and adjust the volume.
- **Custom scenes from one image**: An MCP server and a reusable skill let an agent with image and video generation tools create a complete wallpaper.

### Install and build

Requires macOS 13+ and Xcode Command Line Tools (`xcode-select --install`).

Clone the repository:

```bash
git clone https://github.com/coldmint9/grok-wallpaper.git
cd grok-wallpaper
```

Download `office_2k_v1.wallpaperpack.zip` from [GitHub Releases](https://github.com/coldmint9/grok-wallpaper/releases) and extract it from the repository root:

```bash
unzip -o ~/Downloads/office_2k_v1.wallpaperpack.zip -d packs
```

Build, bundle, and launch with one command:

```bash
bash scripts/build-app.sh
```

The app is created at `release/AgentLiveWallpaper.app`. To pre-render higher frame rates, install FFmpeg and run `bash scripts/bake-fps.sh 60` or `bash scripts/bake-fps.sh 120`, then select that frame rate in the menu bar.

### Three independent environment controls

| Parameter | Values | Controls |
| --- | --- | --- |
| `sky_mode` | `auto`, `dawn`, `day`, `sunset`, `night` | Time of day and exterior skyline; `auto` follows the Mac's local time |
| `weather` | `auto`, `sunny`, `cloudy`, `rainy`, `thunderstorm`, `snowy` | Exterior weather and particles, including glass raindrops, thunderstorms, and snow; `auto` follows live local weather |
| `interior_lighting` | `auto`, `natural`, `warm_lamps`, `dim_focus`, `off` | Interior lighting: automatic, natural, warm lamps, dim focused light, or no interior lighting effects |

Every combination is valid. Changing one axis does not change the others. For example, this combination shows a daytime thunderstorm with warm interior lamps:

```json
{"sky_mode": "day", "weather": "thunderstorm", "interior_lighting": "warm_lamps"}
```

Pass any non-empty subset of these parameters to `wallpaper_set_environment` or `POST /environment`. Omitted parameters remain unchanged. Live weather is provided by [Open-Meteo](https://open-meteo.com/).

### Pre-baked interior and character lighting

The default pack includes two lightmaps aligned to the scene:

- `lighting/lights_on_add.png`: warm lamp light, reflections, and bounce light when the lights are on, composited with screen blending.
- `lighting/lights_off_mul.png`: ambient shading when the lights are off, composited with multiply blending.

These maps are derived from generated lights-on and lights-off reference images of the same scene; they are not the output of a 3D ray tracer. A smooth, low-frequency lighting field covers the character to reduce ghosting during movement. At runtime, the app also adjusts the character's exposure, color, and rim light according to the time of day, weather, and interior lighting. During thunderstorms, the character's rim flash is synchronized with lightning.

### Create a scene from one image

Connect the MCP server as described below. Install `plugin/skills/create-wallpaper-pack/` into your agent's skills directory, or ask the agent to read [SKILL.md](plugin/skills/create-wallpaper-pack/SKILL.md). Then send one character image and a short scene description. The agent uses its own generation tools to create two anchor images, four exterior views, a window mask, and nine videos, and installs the result with `wallpaper_install_pack`. The wallpaper app does not need a model API key.

## Architecture / 架构

```mermaid
flowchart LR
    Agent["AI Agent / Grok Bot"] -->|stdio MCP| MCP["MCP server"]
    Agent -->|HTTP| Bridge["Local HTTP bridge<br/>127.0.0.1:4789"]
    MCP --> Bridge
    Bridge --> Player["State machine<br/>Dual AVPlayer + VideoToolbox"]
    Bridge --> Sky["sky_mode<br/>Exterior sky"]
    Bridge --> Weather["weather<br/>Weather particles"]
    Bridge --> Interior["interior_lighting<br/>Interior lighting"]
    Bridge --> Music["Local BGM"]
    Player --> Desktop["Desktop window<br/>Menu bar only"]
    Sky --> Desktop
    Weather --> Desktop
    Interior --> Desktop
```

The sky and weather layers are clipped to the window glass. Interior lighting is a separate layer, so it can be adjusted without changing the exterior.

## MCP setup / MCP 配置

Requires Node.js 18 or later. The server uses only the Node.js standard library; no `npm install` is needed. Start AgentLiveWallpaper first.

复制 [plugin/mcp.json](plugin/mcp.json) 中的配置到 Cursor 的 `.cursor/mcp.json`。Claude Desktop 或其他不支持 `\${workspaceFolder}` 的客户端，请将路径替换为脚本的绝对路径。Grok Bot 或其他远程 Agent 需要连接到运行在这台 Mac 上的 MCP 服务。

Copy the configuration in [plugin/mcp.json](plugin/mcp.json) into Cursor's `.cursor/mcp.json`. For Claude Desktop and clients that do not expand `\${workspaceFolder}`, replace the path with an absolute path. A remote Grok Bot or other agent must connect to an MCP server running on the same Mac as the wallpaper app.

```json
{
  "mcpServers": {
    "agent-live-wallpaper": {
      "command": "node",
      "args": ["/absolute/path/to/grok-wallpaper/plugin/mcp-server/index.mjs"],
      "env": {
        "AGENT_WALLPAPER_URL": "http://127.0.0.1:4789"
      }
    }
  }
}
```

| MCP tool | Local HTTP endpoint | Request body |
| --- | --- | --- |
| `wallpaper_set_state` | `POST /event` | `{"state":"working","agent":"my-agent"}` |
| `wallpaper_set_environment` | `POST /environment` | Any subset of `sky_mode`, `weather`, `interior_lighting` |
| `wallpaper_list_packs` | `GET /packs` | None; falls back to local directories if the app is unavailable |
| `wallpaper_install_pack` | `POST /packs/activate` | `{"slug":"cyber_study","path":"/Users/.../Library/Application Support/AgentLiveWallpaper/packs/cyber_study"}` |
| `wallpaper_control_bgm` | `POST /bgm` | `{"action":"play"}`; actions: `play`, `pause`, `next`, `set_volume` (with `volume`: 0–1), `load` (with `path`) |

五个 MCP 工具均已接入应用的本地 HTTP 服务。服务仅监听 `127.0.0.1:4789`，接受本机原生客户端的请求。

All five MCP tools are connected to the app's local HTTP service. The service listens only on `127.0.0.1:4789` and accepts requests from local native clients.

Send an agent event directly:

```bash
curl -X POST http://127.0.0.1:4789/event \\
  -H "Content-Type: application/json" \\
  -d '{"state":"thinking","agent":"my-agent"}'
```

Run the MCP smoke test:

```bash
node plugin/mcp-server/smoke-test.mjs
```

## Releases / 发布

Create the default wallpaper archive for a GitHub Release:

```bash
bash scripts/package-release-pack.sh
```

This writes `dist/office_2k_v1.wallpaperpack.zip`. Keep generated videos out of Git and attach the archive to a release.

## License / 许可证

[MIT](LICENSE) © 2026 coldmint9. The software license does not automatically grant rights to third-party characters, images, or music. Make sure you have permission to distribute any custom assets you share.
