# X Pet Bridge（X 桌宠联动扩展）

轻量 Manifest V3 浏览器扩展。在 x.com / twitter.com 上监听点赞、收藏、发帖、输入、滚动和离开页面，通过后台 Service Worker 转发到本机桌宠接口 `http://127.0.0.1:4789/x-interaction`。

内容脚本不直接请求 localhost，避免 HTTPS 页面的混合内容和 Private Network Access 限制。App 未启动时请求会在 1 秒内超时并静默忽略，不影响浏览。

## 发送的事件

| 页面行为 | 事件 |
| --- | --- |
| 点击点赞 `[data-testid="like"]` | `{ "event": "like", "screenX", "screenY", "normalizedX" }` |
| 点击收藏 `[data-testid="bookmark"]` | `{ "event": "bookmark", "screenX", "screenY", "normalizedX" }` |
| 点击发帖 `tweetButton` / `tweetButtonInline` | `{ "event": "post", "screenX", "screenY", "normalizedX" }` |
| 聚焦或输入发帖框 `tweetTextarea_0`（防抖 600ms） | `{ "event": "compose" }` |
| 滚动时间线（最多每 2 秒一次） | `{ "event": "scroll" }` |
| 页面隐藏或窗口失焦 | `{ "event": "leave" }` |

`normalizedX` 会限制在 0.05 到 0.95 之间，方便桌宠按屏幕横向位置移动。

## 安装（Chrome / Arc / Edge / Brave）

1. 打开 `chrome://extensions`（Edge 为 `edge://extensions`，Brave 为 `brave://extensions`）。
2. 打开右上角「开发者模式 / Developer Mode」。
3. 点击「加载已解压的扩展程序 / Load unpacked」。
4. 选择本目录 `plugin/x-pet-bridge`。
5. 打开 https://x.com 即可开始联动。

注意：桌宠 App 需要提供 `POST /x-interaction` 接口后，这些事件才会驱动动作。本扩展只负责采集和转发。
