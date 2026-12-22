# BeefTV 手机版

手机优先的原生 iOS 创作工作台：项目、触摸画布、创作助手分镜、生图/生视频、资产库。
后端接 OpenAI 兼容接口（默认 https://muse.7myz.cn/v1），API Key 只存本机钥匙串，不内置。

- Bundle ID `cn.7myz.beeftv`，iOS 16+，SwiftUI，无第三方依赖
- 版本以 `Configuration/Release.json` 为准，工程由 `scripts/generate_project.py` 生成
- 构建：`bash scripts/build-unsigned.sh` 产出无签名 IPA 到 `dist/`，自己证书签名安装

1.0.2: assistant-first navigation; canvas inside project; preset prompts; drag fix + CI self-tests.

Build retrigger: 2026-12-22 (run #10 cancelled by runner capacity).

1.0.3: discuss-first assistant flow; preset fills composer; confirm plan before building.

1.1.0: Phase 1 assistant tooling — muse-spark tool_calls drive canvas tools (inspect/create/update/connect/delete/generate/plan/quote), plan-confirm executes via tools, tool cards + plan checklist in chat, gated generate/delete confirm.
