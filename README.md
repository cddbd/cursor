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

Phase 2 (unreleased, coordinator integrates): node expansion + batch —
storyboard node （剧本导入 txt/md/docx、AI拆镜、镜头表、逐镜/批量生成首帧与视频）,
audio node （台词 TTS：默认本机语音合成，配置配音模型后走远程 /audio/speech；导入/录音/播放）,
subject cards （角色/场景/道具、参考图、版本/锁定、提示词 @主体 注入设定与参考图、主体库）,
markdown node （编辑+预览）, group node （虚线框、折叠、拖动带成员、拖入/拖出归组）,
canvas multi-select batch generation (concurrency 3, cancel/retry),
agent tools create_storyboard/add_shot/update_shot/create_subject/batch_generate.
1.1.0 projects.json migrates via decodeIfPresent defaults (CI self-tested).

Phase 7 (unreleased, coordinator integrates; backend NOT deployed):
backend-dependent features + 3D director + MCP. Server code in
`server/` (stdlib-only Python: whisper transcribe, ffmpeg
erase-subtitle/upscale/split-scenes/extract-audio/merge/loudness,
vision review forwarding, file-backed project sync with revision
CAS, MCP-over-HTTP tools list/get/push_project; honest 501
capability_missing; `python3 -m unittest test_backend` in server/).
Client: backend settings + capability test, per-project cloud sync
with conflict resolution, auto subtitles (backend whisper ->
on-device SFSpeechRecognizer fallback), 审片 (backend vision ->
direct channel), backend media tools creating nodes, director node
(SceneKit stage, 7 templates, characters/props/cameras, snapshot +
first-frame prompt + multi-camera export, create_director agent
tool), MCP config export + external MCP servers (mcp_call agent
tool, gated). Director/Backend pure logic in CI self-tests.

## 2.0.0 全功能版
Phase 2-7 全部集成：分镜脚本/音频/主体卡/Markdown/分组/导演台节点、批量生成、时间线多轨剪辑导出、多渠道模型与报价、媒体工具、资产库、项目导入导出与桌面互通、Skills/工作流/案例、后端服务（server/，需自行部署）、3D 导演台、MCP 配置导出与外部 MCP 调用。

<!-- build retrigger 2026-12-22 -->
<!-- retrigger 2 -->
<!-- retrigger 3 -->
<!-- retrigger 4 -->

<!-- retrigger 2.0.1 -->

<!-- retrigger 2.1.0 (runner capacity 3) -->

<!-- retrigger 2.1.0 2026-12-25 -->

<!-- retrigger 2.1.0 run35 2026-12-25 -->

<!-- retrigger 2.1.0 run38 2026-12-25 -->
