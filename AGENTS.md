# BeefTV 手机版

- iOS 原生 SwiftUI，显示名 BeefTV，Bundle ID `cn.7myz.beeftv`。
- 版本号以 `Configuration/Release.json` 为准，Xcode 工程由 `scripts/generate_project.py` 生成，不要手改 pbxproj。
- 构建：`bash scripts/build-unsigned.sh` 产出无签名 IPA 到 `dist/`。
- API Key 只存钥匙串，绝不内置进包或仓库。
