---
name: wallpaper-control
description: 用自然语言控制动态壁纸、天气、灯光、桌宠和状态 / Control the live wallpaper, weather, lighting, desktop pet and status.
---

# /wallpaper-control

把用户的自然语言转换成正在运行的 AgentLiveWallpaper MCP 调用。先用 `get_status` 看当前状态，再只改用户提到的项目。

| 用户意图 | 工具 |
| --- | --- |
| 查看状态 | `get_status`，桌宠再用 `control_pet`（不传参数） |
| 切换角色动作 | `wallpaper_set_state`，`state` 为 waking、idle、listening、thinking、searching、loading、working、writing、celebrate、stretch、error |
| 昼夜、天气、室内灯光 | `wallpaper_set_environment`，可分别设置 `sky_mode`、`weather`、`interior_lighting` |
| 分层 / 经典模式 | `set_mode`，`layered` 或 `classic` |
| 开关壁纸 | `set_wallpaper_enabled` |
| 开关动作音效 | `set_audio_enabled` |
| 背景音乐 | `wallpaper_control_bgm` |
| 列出壁纸包 | `wallpaper_list_packs` |
| 桌宠显示、大小、移动、姿势、换包 | `control_pet` |

天气可用：auto、sunny、cloudy、rainy、thunderstorm、snowy。
时间可用：auto、dawn、day、sunset、night。
桌宠大小：small、medium、large、xl。移动：stay、follow、roam。

做完后回报实际生效的状态，不要声称没有调用成功的更改。
