import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        delay = 2 if self.path in ("/search", "/report") else 0
        status = 200 if self.path in ("/", "/healthz", "/search", "/report") else 404
        time.sleep(delay)
        data = json.dumps({"fixture": "route-request-budgets", "path": self.path,
                           "synthetic_delay_ms": delay * 1000}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

ThreadingHTTPServer(("0.0.0.0", int(os.getenv("PORT", "8080"))), Handler).serve_forever()
