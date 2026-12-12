"""Tiny HTTP server for httpcheck tests: python3 server.py PORT

/ok       200
/missing  404
/slow     200 after 300 ms
/flaky    503 for the first two requests, then 200 (to test retries)
"""
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

flaky_calls = 0


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        global flaky_calls
        status = 200
        if self.path == "/missing":
            status = 404
        elif self.path == "/slow":
            time.sleep(0.3)
        elif self.path == "/flaky":
            flaky_calls += 1
            status = 503 if flaky_calls <= 2 else 200
        elif self.path != "/ok":
            status = 404
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
