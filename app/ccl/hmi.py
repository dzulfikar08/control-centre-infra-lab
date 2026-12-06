"""Web HMI (DMZ zone). Serves one static page and proxies two read-only GET endpoints to the
SCADA front-end's read API. It has no command path: operators switching the grid would use a
console inside the control zone, never a DMZ web server."""
import os
import pathlib
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .common import VERSION, exit_on_sigterm

FE = os.environ.get("FE_URL", "http://scada-fe.ccl-control.svc:8080")
PAGE = (pathlib.Path(__file__).parent / "static" / "hmi.html").read_text().replace("__VERSION__", VERSION).encode()
ALLOWED = {"/api/snapshot", "/api/topology", "/api/role"}
HEADERS = {
    "Content-Security-Policy": "default-src 'self'; script-src 'unsafe-inline' 'self'; style-src 'unsafe-inline'",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
}


class H(BaseHTTPRequestHandler):
    server_version = "hmi"
    sys_version = ""

    def log_message(self, *a):
        pass

    def _send(self, code, body, ct):
        self.send_response(code)
        self.send_header("Content-Type", ct)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-HMI-Version", VERSION)
        for k, v in HEADERS.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/healthz":
            return self._send(200, b'{"ok":true,"version":"%s"}' % VERSION.encode(), "application/json")
        if path in ALLOWED:
            try:
                with urllib.request.urlopen(FE + path, timeout=4) as r:
                    return self._send(r.status, r.read(), "application/json")
            except Exception as e:  # noqa: BLE001
                return self._send(502, ('{"error":"%s"}' % str(e).replace('"', "'")).encode(), "application/json")
        if path in ("/", "/index.html"):
            return self._send(200, PAGE, "text/html; charset=utf-8")
        self._send(404, b"not found", "text/plain")


if __name__ == "__main__":
    exit_on_sigterm(float(os.environ.get("SHUTDOWN_GRACE_S", "0")))
    print(f"hmi {VERSION}: :8080 -> {FE}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8080), H).serve_forever()
