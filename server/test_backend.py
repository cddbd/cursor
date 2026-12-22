#!/usr/bin/env python3
"""Stdlib unittest for beeftv_backend.py.

Run:  python3 -m unittest test_backend -v     (from server/)
   or python3 test_backend.py

Covers health/capabilities, token auth, sync CAS (push/pull/list/
409), MCP JSON-RPC (initialize/tools/list/tools/call), honest 501s
for missing whisper/vision/ffmpeg, bad JSON, and — when ffmpeg is
present on the host — real upscale/extract-audio/split-scenes/
loudness round-trips on tiny generated media.
"""

import base64
import json
import shutil
import subprocess
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path

import beeftv_backend as backend


def start_server(cfg):
    server = backend.make_server(cfg, "127.0.0.1", 0)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, "http://127.0.0.1:%d" % server.server_address[1]


class BackendTestCase(unittest.TestCase):
    token = "test-token"

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        cfg = backend.BackendConfig(
            token=self.token,
            data_dir=Path(self.tmp.name),
            # Force the honest-missing paths regardless of host tools.
            whisper_bin="/nonexistent/whisper",
            vision_base_url="", vision_model="",
        )
        self.cfg = cfg
        self.server, self.base = start_server(cfg)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def call(self, method, path, body=None, token="__default__",
             raw=None):
        url = self.base + path
        data = raw
        if body is not None:
            data = json.dumps(body).encode("utf-8")
        req = urllib.request.Request(url, data=data, method=method)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        use_token = self.token if token == "__default__" else token
        if use_token:
            req.add_header("X-BeefTV-Token", use_token)
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                payload = resp.read()
                return resp.status, json.loads(payload) if payload else {}
        except urllib.error.HTTPError as exc:
            payload = exc.read()
            return exc.code, json.loads(payload) if payload else {}


class TestHealthAndAuth(BackendTestCase):
    def test_health_public_and_capabilities(self):
        status, body = self.call("GET", "/health", token=None)
        self.assertEqual(status, 200)
        self.assertTrue(body["ok"])
        self.assertTrue(body["auth_required"])
        caps = body["capabilities"]
        for key in ("ffmpeg", "whisper", "yt_dlp", "vision_review",
                    "sync", "mcp"):
            self.assertIn(key, caps)
        # Forced missing in setUp:
        self.assertFalse(caps["whisper"])
        self.assertFalse(caps["vision_review"])
        self.assertTrue(caps["sync"])
        self.assertTrue(caps["mcp"])

    def test_auth_required(self):
        status, body = self.call("GET", "/sync/list", token=None)
        self.assertEqual(status, 401)
        self.assertEqual(body["error"], "unauthorized")
        status, _ = self.call("GET", "/sync/list", token="wrong")
        self.assertEqual(status, 401)
        status, body = self.call("GET", "/sync/list")
        self.assertEqual(status, 200)
        self.assertEqual(body["projects"], [])

    def test_unknown_route_and_bad_json(self):
        status, body = self.call("POST", "/nope", body={})
        self.assertEqual(status, 404)
        status, body = self.call("POST", "/sync/push", raw=b"{oops")
        self.assertEqual(status, 400)
        self.assertEqual(body["error"], "bad_json")

    def test_body_size_limit(self):
        self.cfg.max_body_bytes = 64
        status, body = self.call(
            "POST", "/sync/push",
            body={"project_id": "p1", "revision": 0,
                  "data": {"name": "x" * 500}})
        self.assertEqual(status, 413)
        self.assertEqual(body["error"], "too_large")


class TestSyncCAS(BackendTestCase):
    def test_push_pull_list_and_conflict(self):
        project = {"name": "测试片", "nodes": [{"id": "n1"}]}
        status, body = self.call("POST", "/sync/push", body={
            "project_id": "proj-1", "revision": 0, "data": project})
        self.assertEqual(status, 200)
        self.assertEqual(body["revision"], 1)

        status, body = self.call("GET", "/sync/pull?project_id=proj-1")
        self.assertEqual(status, 200)
        self.assertEqual(body["revision"], 1)
        self.assertEqual(body["data"]["name"], "测试片")

        # Stale base revision -> 409 with the server revision.
        status, body = self.call("POST", "/sync/push", body={
            "project_id": "proj-1", "revision": 0,
            "data": {"name": "覆盖"}})
        self.assertEqual(status, 409)
        self.assertEqual(body["error"], "revision_conflict")
        self.assertEqual(body["revision"], 1)

        # Correct base -> revision bumps.
        status, body = self.call("POST", "/sync/push", body={
            "project_id": "proj-1", "revision": 1,
            "data": {"name": "测试片 v2", "nodes": []}})
        self.assertEqual(status, 200)
        self.assertEqual(body["revision"], 2)

        status, body = self.call("GET", "/sync/list")
        self.assertEqual(len(body["projects"]), 1)
        self.assertEqual(body["projects"][0]["name"], "测试片 v2")
        self.assertEqual(body["projects"][0]["revision"], 2)

    def test_pull_missing_and_bad_id(self):
        status, body = self.call("GET", "/sync/pull?project_id=ghost")
        self.assertEqual(status, 404)
        status, body = self.call("POST", "/sync/push", body={
            "project_id": "../escape", "revision": 0, "data": {}})
        self.assertEqual(status, 400)
        self.assertEqual(body["error"], "bad_project_id")


class TestCapabilityMissing(BackendTestCase):
    def test_transcribe_501(self):
        status, body = self.call("POST", "/transcribe", body={
            "audio_base64": base64.b64encode(b"fake").decode(),
            "language": "zh"})
        self.assertEqual(status, 501)
        self.assertEqual(body["error"], "capability_missing")
        self.assertEqual(body["capability"], "whisper")

    def test_review_501(self):
        status, body = self.call("POST", "/review", body={
            "frames_base64": [base64.b64encode(b"jpg").decode()]})
        self.assertEqual(status, 501)
        self.assertEqual(body["capability"], "vision_review")

    def test_ffmpeg_501_when_missing(self):
        self.cfg.ffmpeg_bin = "/nonexistent/ffmpeg"
        status, body = self.call("POST", "/media/upscale", body={
            "image_base64": base64.b64encode(b"png").decode(),
            "scale": 2})
        self.assertEqual(status, 501)
        self.assertEqual(body["capability"], "ffmpeg")


class TestMCP(BackendTestCase):
    def rpc(self, method, params=None, rpc_id=1):
        return self.call("POST", "/mcp", body={
            "jsonrpc": "2.0", "id": rpc_id, "method": method,
            "params": params or {}})

    def test_initialize_and_tools_list(self):
        status, body = self.rpc("initialize",
                                {"protocolVersion": "2024-11-05"})
        self.assertEqual(status, 200)
        self.assertEqual(body["result"]["serverInfo"]["name"],
                         "beeftv-backend")
        status, body = self.rpc("tools/list")
        names = [t["name"] for t in body["result"]["tools"]]
        self.assertEqual(names, ["list_projects", "get_project",
                                 "push_project"])
        for tool in body["result"]["tools"]:
            self.assertIn("inputSchema", tool)

    def test_tools_call_roundtrip(self):
        status, body = self.rpc("tools/call", {
            "name": "push_project",
            "arguments": {"project_id": "mcp-1", "revision": 0,
                          "data": {"name": "MCP 片", "nodes": []}}})
        self.assertEqual(status, 200)
        self.assertFalse(body["result"]["isError"])
        pushed = json.loads(body["result"]["content"][0]["text"])
        self.assertEqual(pushed["revision"], 1)

        status, body = self.rpc("tools/call", {
            "name": "list_projects", "arguments": {}})
        listed = json.loads(body["result"]["content"][0]["text"])
        self.assertEqual(listed["projects"][0]["name"], "MCP 片")

        status, body = self.rpc("tools/call", {
            "name": "get_project",
            "arguments": {"project_id": "mcp-1"}})
        got = json.loads(body["result"]["content"][0]["text"])
        self.assertEqual(got["data"]["name"], "MCP 片")

        # Conflict surfaces as isError tool result, not a crash.
        status, body = self.rpc("tools/call", {
            "name": "push_project",
            "arguments": {"project_id": "mcp-1", "revision": 0,
                          "data": {"name": "冲突"}}})
        self.assertTrue(body["result"]["isError"])

    def test_unknown_method_and_tool(self):
        status, body = self.rpc("bogus/method")
        self.assertEqual(body["error"]["code"], -32601)
        status, body = self.rpc("tools/call",
                                {"name": "bogus", "arguments": {}})
        self.assertEqual(body["error"]["code"], -32602)

    def test_mcp_requires_auth_and_post(self):
        status, _ = self.call("POST", "/mcp",
                              body={"jsonrpc": "2.0", "id": 1,
                                    "method": "ping"}, token=None)
        self.assertEqual(status, 401)
        status, body = self.call("GET", "/mcp")
        self.assertEqual(status, 405)


@unittest.skipUnless(shutil.which("ffmpeg"), "host has no ffmpeg")
class TestFFmpegOps(BackendTestCase):
    """Real ffmpeg round-trips on tiny generated media."""

    def make_video(self, seconds=2, with_audio=True, color="red"):
        path = Path(self.tmp.name) / ("v-%s.mp4" % color)
        argv = ["ffmpeg", "-y", "-f", "lavfi",
                "-i", "color=c=%s:s=160x284:r=10:d=%s" % (color, seconds)]
        if with_audio:
            argv += ["-f", "lavfi", "-i",
                     "sine=frequency=440:d=%s" % seconds,
                     "-shortest"]
        argv += ["-c:v", "libx264", "-pix_fmt", "yuv420p"]
        if with_audio:
            argv += ["-c:a", "aac"]
        argv.append(str(path))
        subprocess.run(argv, capture_output=True, check=True)
        return base64.b64encode(path.read_bytes()).decode()

    def make_png(self):
        path = Path(self.tmp.name) / "img.png"
        subprocess.run(
            ["ffmpeg", "-y", "-f", "lavfi",
             "-i", "color=c=blue:s=80x80", "-frames:v", "1", str(path)],
            capture_output=True, check=True)
        return base64.b64encode(path.read_bytes()).decode()

    def test_upscale(self):
        status, body = self.call("POST", "/media/upscale", body={
            "image_base64": self.make_png(), "scale": 2})
        self.assertEqual(status, 200)
        self.assertEqual(body["width"], 160)
        self.assertTrue(body["image_base64"])

    def test_erase_subtitle_blur_and_crop(self):
        video = self.make_video()
        for mode in ("blur", "crop", "black"):
            status, body = self.call(
                "POST", "/media/erase-subtitle",
                body={"video_base64": video, "mode": mode})
            self.assertEqual(status, 200, mode)
            self.assertTrue(body["video_base64"])
            self.assertIn("note", body)

    def test_extract_audio_and_loudness(self):
        video = self.make_video()
        status, body = self.call("POST", "/media/extract-audio",
                                 body={"video_base64": video})
        self.assertEqual(status, 200)
        self.assertTrue(body["audio_base64"])
        status, body = self.call("POST", "/media/loudness",
                                 body={"video_base64": video})
        self.assertEqual(status, 200)
        self.assertIn("input_i", body["loudness"])

    def test_split_scenes_and_merge(self):
        red = self.make_video(color="red")
        blue = self.make_video(color="blue")
        status, body = self.call("POST", "/media/merge", body={
            "videos_base64": [red, blue]})
        self.assertEqual(status, 200)
        self.assertEqual(body["count"], 2)
        status, body = self.call("POST", "/media/split-scenes", body={
            "video_base64": body["video_base64"], "threshold": 0.3})
        self.assertEqual(status, 200)
        self.assertGreaterEqual(len(body["cuts"]), 1)
        self.assertGreaterEqual(len(body["scenes"]), 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
