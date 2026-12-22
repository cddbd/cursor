#!/usr/bin/env python3
"""BeefTV mobile backend (Phase 7).

Standard-library-only HTTP service: no pip dependencies. Heavy media
work shells out to ffmpeg / whisper binaries *if they exist on the
host*; every capability is reported honestly via GET /health and a
missing capability returns HTTP 501 {"error": "capability_missing",
"capability": "..."} instead of faking a result.

Endpoints
  GET  /health                       capabilities (public, no secrets)
  POST /transcribe                   whisper CLI -> subtitle segments
  POST /media/erase-subtitle         ffmpeg bottom-band blur/crop/black
  POST /media/upscale                ffmpeg lanczos scale
  POST /media/split-scenes           ffmpeg scene-cut detection
  POST /media/extract-audio          ffmpeg audio extraction (m4a)
  POST /media/merge                  ffmpeg concat of several videos
  POST /media/loudness               ffmpeg loudnorm measurement
  POST /review                       forward frames to a vision model
  POST /sync/push  GET /sync/pull    file-backed project sync (CAS)
  GET  /sync/list
  POST /mcp                          MCP-over-HTTP JSON-RPC (stateless)

Auth: when BEEFTV_TOKEN is set, every endpoint except /health needs
header  X-BeefTV-Token: <token>.  Media inputs accept either
<kind>_base64 or <kind>_url (http/https) fields.

Run:  BEEFTV_TOKEN=secret python3 beeftv_backend.py --port 18765
See README.md for Uberspace deployment notes.
"""

import argparse
import base64
import binascii
import hmac
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

VERSION = "1.0.0"
PROJECT_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
# Cloud metadata endpoints must never be fetched as "media".
BLOCKED_HOSTS = {"169.254.169.254", "metadata.google.internal"}


@dataclass
class BackendConfig:
    token: str = ""
    data_dir: Path = field(
        default_factory=lambda: Path.home() / ".beeftv-backend")
    max_body_bytes: int = 64 * 1024 * 1024
    ffmpeg_bin: str = "ffmpeg"
    ffprobe_bin: str = "ffprobe"
    whisper_bin: str = ""          # "" = auto-detect
    whisper_model: str = "base"    # openai-whisper name / whisper.cpp path
    yt_dlp_bin: str = "yt-dlp"
    vision_base_url: str = ""      # e.g. https://muse.7myz.cn/v1
    vision_api_key: str = ""
    vision_model: str = ""
    command_timeout: int = 600

    @classmethod
    def from_env(cls):
        cfg = cls()
        cfg.token = os.environ.get("BEEFTV_TOKEN", "")
        if os.environ.get("BEEFTV_DATA_DIR"):
            cfg.data_dir = Path(os.environ["BEEFTV_DATA_DIR"])
        if os.environ.get("BEEFTV_MAX_BODY_MB"):
            try:
                cfg.max_body_bytes = int(
                    float(os.environ["BEEFTV_MAX_BODY_MB"]) * 1024 * 1024)
            except ValueError:
                pass
        cfg.ffmpeg_bin = os.environ.get("BEEFTV_FFMPEG", cfg.ffmpeg_bin)
        cfg.ffprobe_bin = os.environ.get("BEEFTV_FFPROBE", cfg.ffprobe_bin)
        cfg.whisper_bin = os.environ.get("BEEFTV_WHISPER_BIN", "")
        cfg.whisper_model = os.environ.get(
            "BEEFTV_WHISPER_MODEL", cfg.whisper_model)
        cfg.yt_dlp_bin = os.environ.get("BEEFTV_YT_DLP", cfg.yt_dlp_bin)
        cfg.vision_base_url = os.environ.get("BEEFTV_VISION_BASE_URL", "")
        cfg.vision_api_key = os.environ.get("BEEFTV_VISION_API_KEY", "")
        cfg.vision_model = os.environ.get("BEEFTV_VISION_MODEL", "")
        return cfg

    # -- capability probes -------------------------------------------------
    def _which(self, name):
        if not name:
            return None
        if "/" in name:
            return name if os.access(name, os.X_OK) else None
        return shutil.which(name)

    @property
    def ffmpeg(self):
        return self._which(self.ffmpeg_bin)

    @property
    def ffprobe(self):
        return self._which(self.ffprobe_bin)

    @property
    def yt_dlp(self):
        return self._which(self.yt_dlp_bin)

    @property
    def whisper(self):
        """(path, kind) where kind is 'openai' or 'cpp', or (None, '')."""
        candidates = []
        if self.whisper_bin:
            candidates.append(self.whisper_bin)
        candidates += ["whisper", "whisper-cli", "whisper.cpp"]
        for cand in candidates:
            path = self._which(cand)
            if path:
                base = os.path.basename(path)
                kind = "openai" if base == "whisper" else "cpp"
                return path, kind
        return None, ""

    @property
    def vision_configured(self):
        return bool(self.vision_base_url and self.vision_model)

    def capabilities(self):
        whisper_path, _ = self.whisper
        return {
            "ffmpeg": bool(self.ffmpeg),
            "ffprobe": bool(self.ffprobe),
            "whisper": bool(whisper_path),
            "yt_dlp": bool(self.yt_dlp),
            "vision_review": self.vision_configured,
            "sync": True,
            "mcp": True,
        }


class ApiError(Exception):
    def __init__(self, status, error, message="", capability=None,
                 extra=None):
        super().__init__(message or error)
        self.status = status
        self.error = error
        self.message = message or error
        self.capability = capability
        self.extra = extra or {}

    def payload(self):
        body = {"error": self.error, "message": self.message}
        if self.capability:
            body["capability"] = self.capability
        body.update(self.extra)
        return body


def capability_missing(capability, hint):
    return ApiError(501, "capability_missing",
                    "%s 在服务器上不可用：%s" % (capability, hint),
                    capability=capability)


# --------------------------------------------------------------------------
# Sync store (file-backed JSON, revision CAS)
# --------------------------------------------------------------------------

class SyncStore:
    def __init__(self, data_dir):
        self.dir = Path(data_dir) / "projects"
        self.dir.mkdir(parents=True, exist_ok=True)
        self.lock = threading.Lock()

    def _path(self, project_id):
        if not PROJECT_ID_RE.match(project_id or ""):
            raise ApiError(400, "bad_project_id",
                           "project_id 不合法（字母/数字/._-，最长 128）")
        return self.dir / (project_id + ".json")

    def get(self, project_id):
        path = self._path(project_id)
        with self.lock:
            if not path.exists():
                return None
            try:
                return json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                raise ApiError(500, "store_corrupt",
                               "服务器上的项目数据损坏：%s" % project_id)

    def push(self, project_id, base_revision, data):
        """Compare-and-swap: base_revision must equal the stored
        revision (0 / missing for a new project)."""
        path = self._path(project_id)
        with self.lock:
            current = None
            if path.exists():
                try:
                    current = json.loads(path.read_text(encoding="utf-8"))
                except (OSError, ValueError):
                    raise ApiError(500, "store_corrupt",
                                   "服务器上的项目数据损坏：%s" % project_id)
            current_rev = int(current["revision"]) if current else 0
            if int(base_revision or 0) != current_rev:
                raise ApiError(
                    409, "revision_conflict",
                    "服务器版本是 r%d，你基于 r%s 推送，先拉取再决定保留哪边"
                    % (current_rev, base_revision),
                    extra={"revision": current_rev})
            record = {
                "project_id": project_id,
                "revision": current_rev + 1,
                "updated_at": time.strftime(
                    "%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "data": data,
            }
            tmp = path.with_suffix(".tmp")
            tmp.write_text(json.dumps(record, ensure_ascii=False),
                           encoding="utf-8")
            os.replace(tmp, path)
            return record

    def list(self):
        out = []
        with self.lock:
            for path in sorted(self.dir.glob("*.json")):
                try:
                    rec = json.loads(path.read_text(encoding="utf-8"))
                except (OSError, ValueError):
                    continue
                data = rec.get("data") or {}
                out.append({
                    "project_id": rec.get("project_id", path.stem),
                    "revision": rec.get("revision", 0),
                    "updated_at": rec.get("updated_at", ""),
                    "name": data.get("name", "") if isinstance(data, dict)
                            else "",
                })
        return out


# --------------------------------------------------------------------------
# Media helpers
# --------------------------------------------------------------------------

def decode_base64_field(body, *names):
    for name in names:
        value = body.get(name)
        if isinstance(value, str) and value:
            if "," in value and value.startswith("data:"):
                value = value.split(",", 1)[1]
            try:
                return base64.b64decode(value, validate=False)
            except (binascii.Error, ValueError):
                raise ApiError(400, "bad_base64", "%s 不是合法 base64" % name)
    return None


def fetch_url(url, max_bytes):
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        raise ApiError(400, "bad_url", "只支持 http/https 素材地址")
    if parsed.hostname.lower() in BLOCKED_HOSTS:
        raise ApiError(400, "bad_url", "该地址不允许抓取")
    req = urllib.request.Request(
        url, headers={"User-Agent": "BeefTV-Backend/" + VERSION})
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            chunks, total = [], 0
            while True:
                chunk = resp.read(1024 * 256)
                if not chunk:
                    break
                total += len(chunk)
                if total > max_bytes:
                    raise ApiError(413, "too_large", "素材超过大小上限")
                chunks.append(chunk)
            return b"".join(chunks)
    except ApiError:
        raise
    except (urllib.error.URLError, OSError) as exc:
        raise ApiError(502, "fetch_failed", "抓取素材失败：%s" % exc)


def media_bytes(body, kind, max_bytes):
    """kind: 'video' / 'audio' / 'image'. Accepts <kind>_base64,
    <kind>_url, base64, url."""
    data = decode_base64_field(body, kind + "_base64", "base64")
    if data:
        return data
    url = body.get(kind + "_url") or body.get("url")
    if isinstance(url, str) and url:
        return fetch_url(url, max_bytes)
    raise ApiError(400, "missing_media",
                   "需要 %s_base64 或 %s_url" % (kind, kind))


def run_command(argv, timeout, capability="ffmpeg"):
    try:
        proc = subprocess.run(argv, capture_output=True, text=True,
                              timeout=timeout)
    except subprocess.TimeoutExpired:
        raise ApiError(504, "command_timeout",
                       "%s 处理超时（%ds）" % (capability, timeout),
                       capability=capability)
    except OSError as exc:
        raise capability_missing(capability, str(exc))
    return proc


def ffmpeg_or_501(cfg):
    path = cfg.ffmpeg
    if not path:
        raise capability_missing(
            "ffmpeg", "服务器 PATH 里没有 ffmpeg（部署说明见 server/README.md）")
    return path


def probe_media(cfg, path):
    """{'duration': float, 'has_audio': bool, 'width': int, 'height': int}"""
    info = {"duration": 0.0, "has_audio": False, "width": 0, "height": 0}
    ffprobe = cfg.ffprobe
    if ffprobe:
        proc = run_command(
            [ffprobe, "-v", "quiet", "-print_format", "json",
             "-show_format", "-show_streams", str(path)],
            cfg.command_timeout, "ffprobe")
        if proc.returncode == 0:
            try:
                obj = json.loads(proc.stdout)
            except ValueError:
                obj = {}
            fmt = obj.get("format") or {}
            try:
                info["duration"] = float(fmt.get("duration") or 0)
            except (TypeError, ValueError):
                pass
            for stream in obj.get("streams") or []:
                if stream.get("codec_type") == "audio":
                    info["has_audio"] = True
                if stream.get("codec_type") == "video":
                    info["width"] = int(stream.get("width") or 0)
                    info["height"] = int(stream.get("height") or 0)
            return info
    # Fallback: parse `ffmpeg -i` stderr.
    ffmpeg = cfg.ffmpeg
    if ffmpeg:
        proc = run_command([ffmpeg, "-i", str(path)],
                           cfg.command_timeout)
        match = re.search(r"Duration:\s*(\d+):(\d+):([\d.]+)", proc.stderr)
        if match:
            info["duration"] = (int(match.group(1)) * 3600
                                + int(match.group(2)) * 60
                                + float(match.group(3)))
        info["has_audio"] = "Audio:" in proc.stderr
    return info


def write_temp(directory, name, data):
    path = Path(directory) / name
    path.write_bytes(data)
    return path


def b64(data):
    return base64.b64encode(data).decode("ascii")


# --------------------------------------------------------------------------
# Endpoint implementations (pure-ish: cfg + body -> (status, payload))
# --------------------------------------------------------------------------

def op_transcribe(cfg, body):
    whisper_path, kind = cfg.whisper
    if not whisper_path:
        raise capability_missing(
            "whisper",
            "服务器没装 whisper / whisper.cpp；装好后设 BEEFTV_WHISPER_BIN"
            "（手机端可先用本机语音识别兜底）")
    data = media_bytes(body, "audio", cfg.max_body_bytes) \
        if (body.get("audio_base64") or body.get("audio_url")) \
        else media_bytes(body, "video", cfg.max_body_bytes)
    language = str(body.get("language") or "zh")
    with tempfile.TemporaryDirectory(prefix="beeftv-") as tmp:
        src = write_temp(tmp, "input.bin", data)
        segments = []
        if kind == "openai":
            argv = [whisper_path, str(src), "--model", cfg.whisper_model,
                    "--output_format", "json", "--output_dir", tmp,
                    "--fp16", "False"]
            if language and language != "auto":
                argv += ["--language", language]
            proc = run_command(argv, cfg.command_timeout, "whisper")
            out = Path(tmp) / "input.json"
            if proc.returncode != 0 or not out.exists():
                raise ApiError(502, "whisper_failed",
                               "whisper 转写失败：%s"
                               % proc.stderr.strip()[-500:],
                               capability="whisper")
            obj = json.loads(out.read_text(encoding="utf-8"))
            for seg in obj.get("segments") or []:
                segments.append({
                    "start": float(seg.get("start") or 0),
                    "end": float(seg.get("end") or 0),
                    "text": str(seg.get("text") or "").strip(),
                })
            detected = obj.get("language") or language
        else:  # whisper.cpp: needs a model file path + 16kHz wav
            if not os.path.isfile(cfg.whisper_model):
                raise capability_missing(
                    "whisper",
                    "whisper.cpp 需要模型文件，BEEFTV_WHISPER_MODEL "
                    "指向 ggml-*.bin 的路径")
            ffmpeg = ffmpeg_or_501(cfg)
            wav = Path(tmp) / "input.wav"
            proc = run_command(
                [ffmpeg, "-y", "-i", str(src), "-ar", "16000", "-ac", "1",
                 str(wav)], cfg.command_timeout)
            if proc.returncode != 0:
                raise ApiError(400, "bad_media",
                               "音频解码失败，换个文件再试")
            argv = [whisper_path, "-m", cfg.whisper_model, "-f", str(wav),
                    "-oj", "-of", str(Path(tmp) / "out")]
            if language and language != "auto":
                argv += ["-l", language]
            proc = run_command(argv, cfg.command_timeout, "whisper")
            out = Path(tmp) / "out.json"
            if proc.returncode != 0 or not out.exists():
                raise ApiError(502, "whisper_failed",
                               "whisper.cpp 转写失败：%s"
                               % proc.stderr.strip()[-500:],
                               capability="whisper")
            obj = json.loads(out.read_text(encoding="utf-8"))
            for seg in obj.get("transcription") or []:
                offsets = seg.get("offsets") or {}
                segments.append({
                    "start": float(offsets.get("from") or 0) / 1000.0,
                    "end": float(offsets.get("to") or 0) / 1000.0,
                    "text": str(seg.get("text") or "").strip(),
                })
            detected = language
    segments = [s for s in segments if s["text"] and s["end"] > s["start"]]
    return 200, {"segments": segments, "language": detected,
                 "engine": "whisper-" + kind}


def op_erase_subtitle(cfg, body):
    ffmpeg = ffmpeg_or_501(cfg)
    data = media_bytes(body, "video", cfg.max_body_bytes)
    mode = str(body.get("mode") or "blur").lower()
    if mode not in ("blur", "crop", "black"):
        raise ApiError(400, "bad_mode", "mode 只能是 blur / crop / black")
    try:
        band = float(body.get("band_ratio") or 0.16)
    except (TypeError, ValueError):
        band = 0.16
    band = min(0.45, max(0.05, band))
    keep = 1.0 - band
    if mode == "crop":
        vf = "crop=iw:floor(ih*%.4f/2)*2:0:0" % keep
        note = "裁掉底部 %.0f%% 画面（字幕带），画幅会变矮" % (band * 100)
    elif mode == "black":
        vf = ("drawbox=x=0:y=ih*%.4f:w=iw:h=ih*%.4f:color=black:t=fill"
              % (keep, band))
        note = "底部 %.0f%% 涂黑遮住字幕（近似处理，非 AI 修复）" % (band * 100)
    else:
        vf = ("split[a][b];[b]crop=iw:floor(ih*%.4f/2)*2:0:ih*%.4f,"
              "boxblur=luma_radius=6:luma_power=4:"
              "chroma_radius=6:chroma_power=4[blur];"
              "[a][blur]overlay=0:H-h" % (band, keep))
        note = ("底部 %.0f%% 高斯模糊遮住字幕（近似处理，非 AI 修复；"
                "字幕不在底部时调 band_ratio 或用 crop）" % (band * 100))
    with tempfile.TemporaryDirectory(prefix="beeftv-") as tmp:
        src = write_temp(tmp, "in.bin", data)
        dst = Path(tmp) / "out.mp4"
        proc = run_command(
            [ffmpeg, "-y", "-i", str(src), "-vf", vf,
             "-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
             "-c:a", "aac", "-movflags", "+faststart", str(dst)],
            cfg.command_timeout)
        if proc.returncode != 0 or not dst.exists():
            raise ApiError(502, "ffmpeg_failed",
                           "去字幕处理失败：%s" % proc.stderr.strip()[-500:],
                           capability="ffmpeg")
        return 200, {"video_base64": b64(dst.read_bytes()),
                     "mime": "video/mp4", "mode": mode, "note": note}


def op_upscale(cfg, body):
    ffmpeg = ffmpeg_or_501(cfg)
    data = media_bytes(body, "image", cfg.max_body_bytes)
    try:
        scale = float(body.get("scale") or 2)
    except (TypeError, ValueError):
        scale = 2.0
    scale = min(4.0, max(1.25, scale))
    with tempfile.TemporaryDirectory(prefix="beeftv-") as tmp:
        src = write_temp(tmp, "in.bin", data)
        dst = Path(tmp) / "out.png"
        proc = run_command(
            [ffmpeg, "-y", "-i", str(src),
             "-vf", "scale=iw*%.3f:ih*%.3f:flags=lanczos" % (scale, scale),
             str(dst)], cfg.command_timeout)
        if proc.returncode != 0 or not dst.exists():
            raise ApiError(502, "ffmpeg_failed",
                           "超分失败：%s" % proc.stderr.strip()[-500:],
                           capability="ffmpeg")
        info = probe_media(cfg, dst)
        return 200, {"image_base64": b64(dst.read_bytes()),
                     "mime": "image/png", "scale": scale,
                     "width": info["width"], "height": info["height"],
                     "note": "Lanczos 放大（非 AI 超分模型），锐度有限"}


def op_split_scenes(cfg, body):
    ffmpeg = ffmpeg_or_501(cfg)
    data = media_bytes(body, "video", cfg.max_body_bytes)
    try:
        threshold = float(body.get("threshold") or 0.4)
    except (TypeError, ValueError):
        threshold = 0.4
    threshold = min(0.95, max(0.05, threshold))
    with tempfile.TemporaryDirectory(prefix="beeftv-") as tmp:
        src = write_temp(tmp, "in.bin", data)
        info = probe_media(cfg, src)
        proc = run_command(
            [ffmpeg, "-i", str(src),
             "-vf", "select='gt(scene,%.3f)',showinfo" % threshold,
             "-f", "null", "-"],
            cfg.command_timeout)
        cuts = []
        for match in re.finditer(r"pts_time:([\d.]+)", proc.stderr):
            t = float(match.group(1))
            if t > 0.05 and (not cuts or t - cuts[-1] > 0.2):
                cuts.append(round(t, 3))
        duration = info["duration"]
        bounds = [0.0] + cuts + ([duration] if duration > 0 else [])
        scenes = [{"start": bounds[i], "end": bounds[i + 1]}
                  for i in range(len(bounds) - 1)
                  if bounds[i + 1] > bounds[i]]
        return 200, {"cuts": cuts, "scenes": scenes,
                     "duration": duration, "threshold": threshold,
                     "note": "ffmpeg scene 检测的切点；阈值越低切得越碎"}


def op_extract_audio(cfg, body):
    ffmpeg = ffmpeg_or_501(cfg)
    data = media_bytes(body, "video", cfg.max_body_bytes)
    with tempfile.TemporaryDirectory(prefix="beeftv-") as tmp:
        src = write_temp(tmp, "in.bin", data)
        if not probe_media(cfg, src)["has_audio"]:
            raise ApiError(400, "no_audio_track", "这条视频没有音轨")
        dst = Path(tmp) / "out.m4a"
        proc = run_command(
            [ffmpeg, "-y", "-i", str(src), "-vn", "-c:a", "aac",
             "-b:a", "160k", str(dst)], cfg.command_timeout)
        if proc.returncode != 0 or not dst.exists():
            raise ApiError(502, "ffmpeg_failed",
                           "提取音频失败：%s" % proc.stderr.strip()[-500:],
                           capability="ffmpeg")
        return 200, {"audio_base64": b64(dst.read_bytes()),
                     "mime": "audio/mp4"}


def op_merge(cfg, body):
    ffmpeg = ffmpeg_or_501(cfg)
    items = []
    for value in body.get("videos_base64") or []:
        if isinstance(value, str) and value:
            try:
                items.append(base64.b64decode(value))
            except (binascii.Error, ValueError):
                raise ApiError(400, "bad_base64", "videos_base64 有非法项")
    for url in body.get("video_urls") or []:
        if isinstance(url, str) and url:
            items.append(fetch_url(url, cfg.max_body_bytes))
    if len(items) < 2:
        raise ApiError(400, "missing_media",
                       "合并至少需要 2 条视频（videos_base64 / video_urls）")
    if len(items) > 20:
        raise ApiError(400, "too_many", "一次最多合并 20 条")
    with tempfile.TemporaryDirectory(prefix="beeftv-") as tmp:
        paths = [write_temp(tmp, "in%d.bin" % i, data)
                 for i, data in enumerate(items)]
        argv = [ffmpeg, "-y"]
        for path in paths:
            argv += ["-i", str(path)]
        filters, labels = [], []
        for i, path in enumerate(paths):
            filters.append(
                "[%d:v]scale=720:1280:force_original_aspect_ratio=decrease,"
                "pad=720:1280:(ow-iw)/2:(oh-ih)/2,fps=30,setsar=1,"
                "format=yuv420p[v%d]" % (i, i))
            if probe_media(cfg, path)["has_audio"]:
                filters.append(
                    "[%d:a]aresample=44100,aformat=channel_layouts=stereo"
                    "[a%d]" % (i, i))
            else:
                filters.append(
                    "anullsrc=channel_layout=stereo:sample_rate=44100,"
                    "atrim=0:%.3f[a%d]"
                    % (max(0.1, probe_media(cfg, path)["duration"]), i))
            labels.append("[v%d][a%d]" % (i, i))
        filters.append("%sconcat=n=%d:v=1:a=1[v][a]"
                       % ("".join(labels), len(paths)))
        dst = Path(tmp) / "out.mp4"
        argv += ["-filter_complex", ";".join(filters),
                 "-map", "[v]", "-map", "[a]",
                 "-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
                 "-c:a", "aac", "-movflags", "+faststart", str(dst)]
        proc = run_command(argv, cfg.command_timeout)
        if proc.returncode != 0 or not dst.exists():
            raise ApiError(502, "ffmpeg_failed",
                           "合并失败：%s" % proc.stderr.strip()[-500:],
                           capability="ffmpeg")
        return 200, {"video_base64": b64(dst.read_bytes()),
                     "mime": "video/mp4", "count": len(paths),
                     "note": "统一缩放补边到 720x1280 竖版后拼接"}


def op_loudness(cfg, body):
    ffmpeg = ffmpeg_or_501(cfg)
    kind = "video" if (body.get("video_base64") or body.get("video_url")) \
        else "audio"
    data = media_bytes(body, kind, cfg.max_body_bytes)
    with tempfile.TemporaryDirectory(prefix="beeftv-") as tmp:
        src = write_temp(tmp, "in.bin", data)
        proc = run_command(
            [ffmpeg, "-i", str(src), "-vn",
             "-af", "loudnorm=I=-15:TP=-1.5:LRA=11:print_format=json",
             "-f", "null", "-"], cfg.command_timeout)
        match = re.search(r"\{\s*\"input_i\".*?\}", proc.stderr, re.S)
        if not match:
            raise ApiError(400, "no_audio_track",
                           "测不到响度：素材可能没有音轨")
        try:
            measured = json.loads(match.group(0))
        except ValueError:
            raise ApiError(502, "ffmpeg_failed", "loudnorm 输出解析失败",
                           capability="ffmpeg")
        payload = {"loudness": measured, "target_lufs": -15,
                   "note": "input_i 是综合响度 LUFS，短剧成片常用 -15 左右"}
        if body.get("normalize"):
            dst = Path(tmp) / ("out.mp4" if kind == "video" else "out.m4a")
            argv = [ffmpeg, "-y", "-i", str(src)]
            if kind == "video":
                argv += ["-c:v", "copy"]
            argv += ["-af", "loudnorm=I=-15:TP=-1.5:LRA=11",
                     "-c:a", "aac", "-b:a", "160k", str(dst)]
            proc2 = run_command(argv, cfg.command_timeout)
            if proc2.returncode != 0 or not dst.exists():
                raise ApiError(502, "ffmpeg_failed",
                               "响度均衡失败：%s"
                               % proc2.stderr.strip()[-500:],
                               capability="ffmpeg")
            key = "video_base64" if kind == "video" else "audio_base64"
            payload[key] = b64(dst.read_bytes())
            payload["mime"] = "video/mp4" if kind == "video" else "audio/mp4"
            payload["note"] += "；已单遍均衡到约 -15 LUFS（近似）"
        return 200, payload


def op_review(cfg, body):
    if not cfg.vision_configured:
        raise capability_missing(
            "vision_review",
            "服务器没配 BEEFTV_VISION_BASE_URL / BEEFTV_VISION_MODEL"
            "（手机端可直连当前渠道的多模态模型审片）")
    frames = body.get("frames_base64") or []
    if not isinstance(frames, list) or not frames:
        raise ApiError(400, "missing_media", "需要 frames_base64 抽帧数组")
    frames = frames[:8]
    prompt = str(body.get("prompt") or
                 "你是短剧审片员。看这几帧画面，指出：构图/人物一致性/"
                 "字幕遮挡/画质问题，并给出可执行的修改建议，简洁分条。")
    content = [{"type": "text", "text": prompt}]
    for frame in frames:
        if isinstance(frame, str) and frame:
            url = frame if frame.startswith("data:") else \
                "data:image/jpeg;base64," + frame
            content.append({"type": "image_url",
                            "image_url": {"url": url}})
    payload = {"model": cfg.vision_model, "stream": False,
               "messages": [{"role": "user", "content": content}]}
    base = cfg.vision_base_url.rstrip("/")
    req = urllib.request.Request(
        base + "/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json",
                 "Authorization": "Bearer " + cfg.vision_api_key},
        method="POST")
    try:
        with urllib.request.urlopen(req, timeout=300) as resp:
            obj = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", "replace")[:500]
        raise ApiError(502, "vision_failed",
                       "视觉模型返回 HTTP %d：%s" % (exc.code, detail),
                       capability="vision_review")
    except (urllib.error.URLError, OSError, ValueError) as exc:
        raise ApiError(502, "vision_failed", "视觉模型请求失败：%s" % exc,
                       capability="vision_review")
    choices = obj.get("choices") or []
    message = (choices[0].get("message") or {}) if choices else {}
    text = message.get("content") or ""
    if isinstance(text, list):
        text = "".join(part.get("text", "") for part in text
                       if isinstance(part, dict))
    if not str(text).strip():
        raise ApiError(502, "vision_failed",
                       "视觉模型没返回内容，模型可能看不了图",
                       capability="vision_review")
    return 200, {"review": str(text).strip(), "model": cfg.vision_model,
                 "frames": len(frames)}


# --------------------------------------------------------------------------
# MCP-over-HTTP (stateless JSON-RPC; tools over the sync store)
# --------------------------------------------------------------------------

MCP_TOOLS = [
    {
        "name": "list_projects",
        "description": "列出已同步到 BeefTV 后端的项目（id/名称/版本）",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "get_project",
        "description": "读取一个已同步项目的完整数据（画布节点/连线/时间线）",
        "inputSchema": {
            "type": "object",
            "properties": {"project_id": {"type": "string"}},
            "required": ["project_id"],
        },
    },
    {
        "name": "push_project",
        "description": "把修改后的项目数据推回后端（revision 必须等于当前版本，"
                       "冲突返回错误，先 get_project 再改）",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project_id": {"type": "string"},
                "revision": {"type": "integer"},
                "data": {"type": "object"},
            },
            "required": ["project_id", "revision", "data"],
        },
    },
]


def mcp_dispatch(store, body):
    """Returns (status, payload-or-None)."""
    if not isinstance(body, dict):
        return 400, {"jsonrpc": "2.0", "id": None,
                     "error": {"code": -32600, "message": "Invalid Request"}}
    rpc_id = body.get("id")
    method = body.get("method") or ""
    params = body.get("params") or {}

    def result(value):
        return 200, {"jsonrpc": "2.0", "id": rpc_id, "result": value}

    def error(code, message):
        return 200, {"jsonrpc": "2.0", "id": rpc_id,
                     "error": {"code": code, "message": message}}

    if method == "initialize":
        return result({
            "protocolVersion": params.get("protocolVersion")
                               or "2024-11-05",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "beeftv-backend", "version": VERSION},
        })
    if method.startswith("notifications/"):
        return 202, None
    if method == "ping":
        return result({})
    if method == "tools/list":
        return result({"tools": MCP_TOOLS})
    if method == "tools/call":
        name = params.get("name") or ""
        args = params.get("arguments") or {}
        try:
            if name == "list_projects":
                value = {"projects": store.list()}
            elif name == "get_project":
                record = store.get(str(args.get("project_id") or ""))
                if record is None:
                    raise ApiError(404, "not_found", "项目还没同步到后端")
                value = record
            elif name == "push_project":
                record = store.push(str(args.get("project_id") or ""),
                                    args.get("revision") or 0,
                                    args.get("data") or {})
                value = {"project_id": record["project_id"],
                         "revision": record["revision"],
                         "updated_at": record["updated_at"]}
            else:
                return error(-32602, "未知工具：%s" % name)
        except ApiError as exc:
            return result({
                "content": [{"type": "text",
                             "text": json.dumps(exc.payload(),
                                                ensure_ascii=False)}],
                "isError": True,
            })
        return result({
            "content": [{"type": "text",
                         "text": json.dumps(value, ensure_ascii=False)}],
            "isError": False,
        })
    return error(-32601, "Method not found: %s" % method)


# --------------------------------------------------------------------------
# HTTP handler
# --------------------------------------------------------------------------

def make_handler(cfg, store):
    class Handler(BaseHTTPRequestHandler):
        server_version = "BeefTVBackend/" + VERSION
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):  # keep logs terse
            sys.stderr.write("%s %s\n" % (self.address_string(),
                                          fmt % args))

        # -- plumbing ------------------------------------------------------
        def _send(self, status, payload):
            if payload is None:
                self.send_response(status)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _authorized(self):
            if not cfg.token:
                return True
            given = self.headers.get("X-BeefTV-Token") or ""
            return hmac.compare_digest(given, cfg.token)

        def _read_json(self):
            length = int(self.headers.get("Content-Length") or 0)
            if length > cfg.max_body_bytes:
                raise ApiError(413, "too_large",
                               "请求体超过上限 %d MB"
                               % (cfg.max_body_bytes // (1024 * 1024)))
            raw = self.rfile.read(length) if length > 0 else b""
            if not raw:
                return {}
            try:
                obj = json.loads(raw.decode("utf-8"))
            except (ValueError, UnicodeDecodeError):
                raise ApiError(400, "bad_json", "请求体不是合法 JSON")
            if not isinstance(obj, dict):
                raise ApiError(400, "bad_json", "请求体必须是 JSON 对象")
            return obj

        def _guard(self):
            if not self._authorized():
                raise ApiError(401, "unauthorized",
                               "缺少或错误的 X-BeefTV-Token")

        # -- routes --------------------------------------------------------
        def do_GET(self):
            try:
                parsed = urllib.parse.urlparse(self.path)
                path = parsed.path.rstrip("/") or "/"
                if path == "/health":
                    self._send(200, {
                        "ok": True, "version": VERSION,
                        "auth_required": bool(cfg.token),
                        "capabilities": cfg.capabilities(),
                    })
                    return
                self._guard()
                if path == "/sync/list":
                    self._send(200, {"projects": store.list()})
                elif path == "/sync/pull":
                    query = urllib.parse.parse_qs(parsed.query)
                    project_id = (query.get("project_id") or [""])[0]
                    record = store.get(project_id)
                    if record is None:
                        raise ApiError(404, "not_found",
                                       "这个项目还没同步到后端")
                    self._send(200, record)
                elif path == "/mcp":
                    raise ApiError(405, "method_not_allowed",
                                   "MCP 端点只接受 POST JSON-RPC"
                                   "（无状态，不提供 SSE 流）")
                else:
                    raise ApiError(404, "not_found", "没有这个接口：%s" % path)
            except ApiError as exc:
                self._send(exc.status, exc.payload())
            except BrokenPipeError:
                pass
            except Exception as exc:  # never hang a request
                self._send(500, {"error": "internal",
                                 "message": "服务器内部错误：%s" % exc})

        def do_POST(self):
            try:
                path = urllib.parse.urlparse(self.path).path.rstrip("/") or "/"
                self._guard()
                body = self._read_json()
                routes = {
                    "/transcribe": op_transcribe,
                    "/media/erase-subtitle": op_erase_subtitle,
                    "/media/upscale": op_upscale,
                    "/media/split-scenes": op_split_scenes,
                    "/media/extract-audio": op_extract_audio,
                    "/media/merge": op_merge,
                    "/media/loudness": op_loudness,
                    "/review": op_review,
                }
                if path in routes:
                    status, payload = routes[path](cfg, body)
                    self._send(status, payload)
                elif path == "/sync/push":
                    record = store.push(
                        str(body.get("project_id") or ""),
                        body.get("revision") or 0,
                        body.get("data"))
                    self._send(200, {
                        "project_id": record["project_id"],
                        "revision": record["revision"],
                        "updated_at": record["updated_at"],
                    })
                elif path == "/mcp":
                    status, payload = mcp_dispatch(store, body)
                    self._send(status, payload)
                else:
                    raise ApiError(404, "not_found", "没有这个接口：%s" % path)
            except ApiError as exc:
                self._send(exc.status, exc.payload())
            except BrokenPipeError:
                pass
            except Exception as exc:
                self._send(500, {"error": "internal",
                                 "message": "服务器内部错误：%s" % exc})

    return Handler


def make_server(cfg, host="127.0.0.1", port=18765):
    store = SyncStore(cfg.data_dir)
    return ThreadingHTTPServer((host, port), make_handler(cfg, store))


def main(argv=None):
    parser = argparse.ArgumentParser(description="BeefTV mobile backend")
    parser.add_argument("--host", default=os.environ.get(
        "BEEFTV_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(
        os.environ.get("BEEFTV_PORT", "18765")))
    parser.add_argument("--data-dir", default="")
    args = parser.parse_args(argv)
    cfg = BackendConfig.from_env()
    if args.data_dir:
        cfg.data_dir = Path(args.data_dir)
    server = make_server(cfg, args.host, args.port)
    print("BeefTV backend %s on http://%s:%d  capabilities=%s  auth=%s"
          % (VERSION, args.host, args.port, cfg.capabilities(),
             "token" if cfg.token else "OFF (set BEEFTV_TOKEN!)"),
          flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
