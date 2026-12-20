#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0
"""Opens GPUI's page in the macOS runner's Safari, without the simulator (4rtofl/Gasho.iOS#2).

The simulator's Metal host crashes on GPUI's draws; Safari on the same runner draws with the runner's GPU itself. This
serves the built page (web/dist) on localhost with the headers the shell gives it (COOP, COEP, the wasm type), opens it
with safaridriver (plain W3C WebDriver over HTTP), waits for the page's first frame drawn at the window's size (the
messages it meant for the shell, kept in `gashoPage.messages`: web/index.js), and checks the screen is not blank, seen
three ways: WebDriver's screenshot (safari.png), macOS's own capture of the screen (screen.png), and the canvas itself
at the first frame (canvas.png, from `gashoPage.canvasImage`; the page keeps its drawing buffer: ?preserve). It writes
a Markdown summary, the page's messages and the images to the output folder.

  safari-smoke.py <web dist folder> <output folder>

Exits 1 when the first frame does not come or the screenshot is blank. safaridriver must be enabled first
(`sudo safaridriver --enable`).
"""

import base64
import functools
import http.server
import json
import pathlib
import subprocess
import sys
import threading
import time
import urllib.request

import importlib.util

spec = importlib.util.spec_from_file_location("check_events", pathlib.Path(__file__).with_name("check-events.py"))
check_events = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_events)

PAGE_PORT = 8417
DRIVER_PORT = 4444
FIRST_FRAME_TIMEOUT = 120


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".wasm": "application/wasm",
                      ".js": "text/javascript", ".otf": "font/otf"}

    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_message(self, *args):
        pass


def request(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{DRIVER_PORT}{path}", data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as response:
        return json.loads(response.read() or b"{}").get("value")


def main():
    dist = pathlib.Path(sys.argv[1]).resolve()
    out = pathlib.Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", PAGE_PORT), functools.partial(Handler, directory=str(dist)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    driver = subprocess.Popen(["safaridriver", "-p", str(DRIVER_PORT)], stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    lines = ["## macOS の Safari で GPUI のページ", ""]
    failures = []
    messages = []
    try:
        for _ in range(30):
            try:
                request("GET", "/status")
                break
            except OSError:
                time.sleep(1)
        session = request("POST", "/session", {"capabilities": {"alwaysMatch": {"browserName": "safari"}}})["sessionId"]
        base = f"/session/{session}"
        request("POST", f"{base}/window/rect", {"x": 0, "y": 0, "width": 480, "height": 960})
        started = time.monotonic()
        request("POST", f"{base}/url", {"url": f"http://localhost:{PAGE_PORT}/index.html?preserve&snapshot"})
        first_frame = None
        while time.monotonic() - started < FIRST_FRAME_TIMEOUT:
            messages = request("POST", f"{base}/execute/sync",
                               {"script": "return globalThis.gashoPage ? globalThis.gashoPage.messages : [];", "args": []})
            first_frame = next((m for m in messages if m.get("type") == "firstFrame"), None)
            if first_frame:
                break
            time.sleep(1)
        if first_frame:
            # Let the frame with the reported values come, as on the simulator.
            time.sleep(4)
            messages = request("POST", f"{base}/execute/sync",
                               {"script": "return globalThis.gashoPage.messages;", "args": []})
        else:
            failures.append(f"Safari: the page did not send `first-frame` within {FIRST_FRAME_TIMEOUT} s")
        shot = out / "safari.png"
        shot.write_bytes(base64.b64decode(request("GET", f"{base}/screenshot")))
        subprocess.run(["screencapture", "-x", str(out / "screen.png")], check=False)
        image = request("POST", f"{base}/execute/sync",
                        {"script": "return globalThis.gashoPage ? globalThis.gashoPage.canvasImage || null : null;",
                         "args": []})
        if image and image.startswith("data:image/png;base64,"):
            (out / "canvas.png").write_bytes(base64.b64decode(image.split(",", 1)[1]))
        request("DELETE", base)
    finally:
        driver.terminate()
        server.shutdown()

    (out / "messages.json").write_text(json.dumps(messages, ensure_ascii=False, indent=1))
    if first_frame:
        canvas = first_frame.get("canvas") or {}
        lines.append(f"- 最初の絵：ページの読み込みから {first_frame.get('sinceNavigationMs')} ms、"
                     f"canvas {canvas.get('backing')}（CSS {canvas.get('css')}、DPR {canvas.get('devicePixelRatio')}）")
    else:
        lines.append("- 最初の絵：**知らせが無い**")
        drawn_part = canvas.get("drawn") or {}
        lines.append(f"- 最初の絵の canvas を読み返して：背景 {drawn_part.get('ground')} と違う画素 {drawn_part.get('share', 0):.1%}、"
                     f"範囲 {drawn_part.get('box')}")
    titles = {"safari.png": "WebDriver で撮った画面", "screen.png": "macOS の screencapture で撮った画面",
              "canvas.png": "最初の絵の canvas（toDataURL）"}
    for name, title in titles.items():
        path = out / name
        if not path.exists():
            lines.append(f"- {title}：**無い**")
            continue
        share, drawn = check_events.screenshot_drawn(path)
        if name == "safari.png" and share < check_events.MIN_DRAWN:
            failures.append(f"Safari: {drawn} pixels ({share:.2%}) differ from the ground; the screen is blank")
        lines.append(f"- {title}：背景と違う画素 {drawn}（{share:.1%}）"
                     f"{'' if share >= check_events.MIN_DRAWN else ' **何も描かれていない**'}")
    report = next((m.get("values") for m in reversed(messages) if m.get("type") == "report" and "backend" in (m.get("values") or {})), None)
    if report:
        lines.append(f"- 描く仕組み：{report.get('backend')}（WebGPU の adapter：{report.get('webgpuAdapter') or 'なし'}、"
                     f"わけ：{report.get('webgpuError') or 'なし'}）")
        plugin = report.get("plugin") or {}
        lines.append(f"- プラグイン：返した {plugin.get('returned')}、描いた {plugin.get('drawn')}")
    for message in messages:
        values = message.get("values") or {}
        if "pageError" in values:
            failures.append(f"Safari: page error: {values['pageError']}")
            lines.append(f"- **page-error**：{values['pageError']}")
    console = (report or {}).get("console") or []
    if console:
        lines += ["", "```", *console, "```"]
    print("\n".join(lines))
    for failure in failures:
        print(f"::error::{failure}", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
