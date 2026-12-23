#!/usr/bin/env python3
"""T04 demo: endpoint that is healthy but always fails chat completions.
Used to inject a bench_runner failure (exit 1) through the tee pipeline."""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer

class H(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self._send(200, {"status": "ok"})
        elif self.path == "/v1/models":
            self._send(200, {"data": [{"id": "qwen4"}]})
        elif self.path == "/metrics":
            self._send(200, {})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        # every generation request fails -> bench_runner records failures -> exit 1
        self._send(500, {"error": {"message": "injected failure", "type": "server_error"}})

    def log_message(self, *a):
        pass

HTTPServer(("127.0.0.1", 8901), H).serve_forever()
