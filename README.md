# 程多音乐小组件 (ChengduoWidget)

WidgetKit extension for 程多音乐 (`cn.7myz.music.widget`), built on a
GitHub Actions macOS runner because the main app is built on Linux
(no Swift/Xcode there). This repo contains only the widget source —
no secrets, no main-app source.

- `ChengduoWidget/ChengduoWidget.swift` — small 正在播放 / medium+large
  每日推荐+一起听 / lock-screen accessory widgets.
- `build-widget.sh` — swiftc against the iPhoneOS SDK, emits
  `dist/ChengduoWidget.appex.zip` and base64 chunks under `built/`
  (committed back by CI so the Linux machine can fetch via API).
- Data: App Group `group.cn.7myz.music` snapshot written by the main
  app; public `music.php?action=new_songs` fallback for recommendations.
