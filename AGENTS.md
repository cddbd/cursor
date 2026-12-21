# 程多短剧

- iOS 原生 SwiftUI 客户端，显示名「程多短剧」，Bundle ID `cn.7myz.hongguo`。
- 版本号以 `Configuration/Release.json` 为准，Xcode 工程由
  `scripts/generate_project.py` 生成，不要手改 pbxproj。
- 构建：`bash scripts/build-unsigned.sh` 产出无签名 IPA 到 `dist/`。
- 播放连贯性：下一集预加载默认开启，改动播放逻辑时不要回退。
