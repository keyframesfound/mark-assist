#!/usr/bin/env python3
"""Live view of the iOS simulator in a browser tab.

Serves a single page that polls simulator screenshots. Run:
    python3 tools/live_viewer.py [UDID]
Then open http://localhost:8899
"""
import io
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UDID = sys.argv[1] if len(sys.argv) > 1 else "booted"

PAGE = """<!doctype html>
<html><head><meta charset="utf-8"><title>Mark Assist — Live</title>
<style>
  body { margin:0; background:#111; display:flex; flex-direction:column;
         align-items:center; font-family:-apple-system; color:#eee; }
  h1 { font-size:14px; font-weight:500; margin:10px; color:#999; }
  img { max-height: calc(100vh - 60px); border-radius: 18px;
        box-shadow: 0 12px 60px rgba(0,0,0,.6); }
</style></head>
<body>
<h1>Mark Assist — live simulator view</h1>
<img id="frame" alt="live">
<script>
  const img = document.getElementById('frame');
  let busy = false;
  async function refresh() {
    if (busy) return;
    busy = true;
    try {
      const r = await fetch('/shot?ts=' + Date.now(), {cache: 'no-store'});
      const blob = await r.blob();
      const url = URL.createObjectURL(blob);
      img.src = url;
      setTimeout(() => URL.revokeObjectURL(url), 3000);
    } catch (e) { /* keep last frame */ }
    busy = false;
    setTimeout(refresh, 500);
  }
  refresh();
</script>
</body></html>"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path.startswith("/shot"):
            data = take_screenshot()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        else:
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(PAGE)))
            self.end_headers()
            self.wfile.write(PAGE.encode())


def take_screenshot():
    result = subprocess.run(
        ["xcrun", "simctl", "io", UDID, "screenshot", "--type=png", "-"],
        capture_output=True,
    )
    return result.stdout or empty_png()


def empty_png():
    # 1x1 transparent PNG fallback
    return bytes.fromhex(
        "89504e470d0a1a0a0000000d494844520000000100000001080600000"
        "01f15c4890000000d4944415478da63fcffff3f0300050201cfa02d0d"
        "0000000049454e44ae426082"
    )


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 8899), Handler)
    print("Live view at http://localhost:8899  (Ctrl+C to stop)")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        while True:
            threading.Event().wait(1)
    except KeyboardInterrupt:
        pass
