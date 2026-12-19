#!/usr/bin/env python3
"""Tiny local HTTP server for M3 hx/http e2e (127.0.0.1:18080)."""
import gzip, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *args):
        sys.stdout.write("[server] %s conn=%d\n" % (fmt % args, id(self.connection) % 100000)); sys.stdout.flush()
    def do_GET(self):
        if self.path.startswith("/redirect"):
            self.send_response(302)
            self.send_header("Location", "/get?from=redir")
            self.send_header("Content-Length", "0"); self.end_headers()
        elif self.path.startswith("/chunked"):
            parts = [b"<span id=\"remote\">chunked-", b"ok</span>"]
            self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Transfer-Encoding", "chunked"); self.end_headers()
            for p in parts:
                self.wfile.write(b"%x\r\n" % len(p) + p + b"\r\n")
            self.wfile.write(b"0\r\n\r\n")
        elif self.path.startswith("/gzip"):
            body = gzip.compress(b"<span id=\"remote\">gzip-body-ok</span>")
            self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
        elif self.path.startswith("/get") or self.path.startswith("/echo"):
            hdr = self.headers.get("X-Test", "")
            body = ("<span id=\"remote\">hello-get path=%s hdr=%s</span>" % (self.path, hdr)).encode()
            self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
        else:
            self.send_response(404); self.end_headers()
    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        data = self.rfile.read(n).decode("utf-8", "replace")
        if self.path.startswith("/post"):
            body = ("<span id=\"remote\">POST:%s</span>" % data).encode()
            self.send_response(200); self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
        else:
            self.send_response(404); self.end_headers()

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18080
    HTTPServer(("127.0.0.1", port), H).serve_forever()
