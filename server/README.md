# BeefTV 后端（Phase 7）

手机版的重处理/同步服务：转写字幕、去字幕、超分、拆镜、提取音频、合并、响度、审片、项目云同步、MCP 端点。
**纯 Python 标准库，零 pip 依赖**；重活调用宿主机上的 `ffmpeg` / `whisper` 二进制，没有就诚实返回
`501 {"error":"capability_missing","capability":"..."}`，绝不假装处理。能力清单看 `GET /health`。

> 本仓库只带代码，**没有部署**。部署到哪台 Uberspace、用哪个域名，由你拍板后再做。

## 本地跑 / 测试

```bash
cd server
python3 -m unittest test_backend -v     # 17 个测试，含真实 ffmpeg 往返（宿主机有 ffmpeg 时）
BEEFTV_TOKEN=换成你的口令 python3 beeftv_backend.py --port 18765
curl http://127.0.0.1:18765/health
```

## 环境变量

| 变量 | 说明 |
|---|---|
| `BEEFTV_TOKEN` | **必填（对外暴露前）**。请求头 `X-BeefTV-Token` 校验；不设则无鉴权，只适合本机调试 |
| `BEEFTV_HOST` / `BEEFTV_PORT` | 监听地址/端口，默认 `127.0.0.1:18765`（只听本机，靠反代对外） |
| `BEEFTV_DATA_DIR` | 同步数据目录，默认 `~/.beeftv-backend`（项目 JSON 在 `projects/` 下） |
| `BEEFTV_MAX_BODY_MB` | 请求体上限，默认 64 |
| `BEEFTV_FFMPEG` / `BEEFTV_FFPROBE` / `BEEFTV_YT_DLP` | 二进制路径（默认走 PATH） |
| `BEEFTV_WHISPER_BIN` | whisper 可执行文件：openai-whisper 的 `whisper` 或 whisper.cpp 的 `whisper-cli` |
| `BEEFTV_WHISPER_MODEL` | openai-whisper 填模型名（`base`/`small`…）；whisper.cpp 填 `ggml-*.bin` 路径 |
| `BEEFTV_VISION_BASE_URL` / `BEEFTV_VISION_API_KEY` / `BEEFTV_VISION_MODEL` | 审片用的 OpenAI 兼容多模态端点，如你的 muse 反代 `https://muse.7myz.cn/v1` + key + 能看图的模型名；不配则 `/review` 返回 501，手机端改走直连渠道审片 |

## 接口一览

鉴权：除 `/health` 外都要 `X-BeefTV-Token`。素材输入二选一：`<kind>_base64` 或 `<kind>_url`（http/https，服务端抓取）。
错误统一 `{"error": "...", "message": "...", "capability": "..."?}`。

| 接口 | 入参 | 返回 |
|---|---|---|
| `GET /health` | — | `{ok, version, auth_required, capabilities:{ffmpeg,ffprobe,whisper,yt_dlp,vision_review,sync,mcp}}` |
| `POST /transcribe` | `audio_base64/audio_url`（或 video_*）, `language`（默认 zh） | `{segments:[{start,end,text}], language, engine}` |
| `POST /media/erase-subtitle` | `video_*`, `mode`: blur/crop/black, `band_ratio`（默认 0.16） | `{video_base64, mime, note}` — 底部字幕带近似处理，非 AI 修复，note 里写明 |
| `POST /media/upscale` | `image_*`, `scale`（1.25–4） | `{image_base64, width, height, note}` — Lanczos 放大，非 AI 超分 |
| `POST /media/split-scenes` | `video_*`, `threshold`（默认 0.4） | `{cuts:[秒], scenes:[{start,end}], duration}` |
| `POST /media/extract-audio` | `video_*` | `{audio_base64, mime: audio/mp4}` |
| `POST /media/merge` | `videos_base64[]` / `video_urls[]`（2–20 条） | `{video_base64}` — 统一 720×1280 补边拼接 |
| `POST /media/loudness` | `video_*`/`audio_*`, `normalize`（可选） | `{loudness:{input_i,...}, target_lufs:-15}`；normalize 时附均衡后媒体 |
| `POST /review` | `frames_base64[]`（≤8）, `prompt` | `{review, model, frames}` |
| `POST /sync/push` | `project_id, revision（你基于的版本）, data` | `{revision: 新版本}`；版本对不上 `409 revision_conflict` 带服务器 revision |
| `GET /sync/pull?project_id=` | — | `{project_id, revision, updated_at, data}` |
| `GET /sync/list` | — | `{projects:[{project_id, revision, updated_at, name}]}` |
| `POST /mcp` | JSON-RPC 2.0 | MCP 无状态端点：`initialize` / `tools/list` / `tools/call`（list_projects / get_project / push_project，操作同步库） |

## Uberspace 部署（示例，未执行）

Uberspace 8 自带 python3；ffmpeg/whisper 视账号环境而定，没有就对应能力 501，其余照常
（同步/MCP/审片转发不需要 ffmpeg）。先在服务器上确认：`python3 --version; which ffmpeg whisper`。

```bash
# 1) 放代码（示例路径）
mkdir -p ~/beeftv-backend && cp beeftv_backend.py ~/beeftv-backend/

# 2) systemd user service
mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/beeftv-backend.service <<'EOF'
[Unit]
Description=BeefTV backend
After=network.target

[Service]
WorkingDirectory=%h/beeftv-backend
Environment=BEEFTV_TOKEN=换成你的长口令
Environment=BEEFTV_DATA_DIR=%h/beeftv-backend/data
Environment=BEEFTV_PORT=18765
# 按需取消注释：
#Environment=BEEFTV_VISION_BASE_URL=https://muse.7myz.cn/v1
#Environment=BEEFTV_VISION_API_KEY=...
#Environment=BEEFTV_VISION_MODEL=...
#Environment=BEEFTV_WHISPER_BIN=%h/bin/whisper-cli
#Environment=BEEFTV_WHISPER_MODEL=%h/models/ggml-base.bin
ExecStart=/usr/bin/python3 %h/beeftv-backend/beeftv_backend.py
Restart=on-failure

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now beeftv-backend
curl http://127.0.0.1:18765/health
```

3) 对外域名：Uberspace 用 `uberspace web backend set <域名> --http --port 18765` 把域名反代到本机端口
（具体子命令以该账号 `uberspace web backend --help` 为准），或走你现有的反代方式。
手机端在「我的 → 后端服务」填 `https://<域名>` + 同一个 token，点「测试连接」看能力清单。

4) whisper 可选安装：whisper.cpp 编译一个 `whisper-cli` + 下载 ggml 模型（base 约 140MB）放 `~/bin`/`~/models`；
或 `pip install --user openai-whisper`（重，Uberspace 配额内慎装）。不装也能用：手机端自动字幕会退回本机语音识别。

## 安全注意

- token 等于全部权限（同步读写、让服务器抓 URL、跑 ffmpeg）。口令用长随机串，只填在手机钥匙串和服务器环境变量里；
  MCP 配置导出里带 token，**不要把导出的 JSON 发给别人**。
- 素材 URL 由服务器抓取（已挡云元数据地址）；不要把 token 给不可信的人，否则等于给了一个内网抓取器。
- 同步数据是明文 JSON 文件，注意账号目录权限；备份就是拷 `data/projects/`。
