#!/usr/bin/env python3
"""Tiny local HTTP/1.1 server for the M3 spikes/net e2e tests.

Routes (all on 127.0.0.1, `Connection: close`, `Content-Length`):
  GET  /hello  -> 200 `hello, hn\\n`
  POST /echo   -> 200 echoes the raw request body
  GET  /big    -> 200 128 KiB deterministic ASCII body (BIG_BODY)
  GET  /empty  -> 200 empty body
  else         -> 404

Writes one JSON line per request to `--log` (method/path/body/host/connection/
content_length/content_type). Prints `PORT=<n>` on stdout once listening
(port 0 picks a free ephemeral port; pass `--port <n>` to fix it).

Standalone:  python3 spikes/net/server.py --port 18091 --log spikes/net/out/server.jsonl
"""
import argparse
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BIG_SIZE = 131072
BIG_UNIT = b"abcdefghijklmnopqrstuvwxyz0123456789\n"
BIG_BODY = (BIG_UNIT * (BIG_SIZE // len(BIG_UNIT) + 1))[:BIG_SIZE]
HELLO_BODY = b"hello, hn\n"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass  # quiet; request records go to --log, controlled by verify.py

    def _record(self, body_text):
        if not self.server.log_path:
            return
        rec = {
            "method": self.command,
            "path": self.path,
            "host": self.headers.get("Host", ""),
            "connection": self.headers.get("Connection", ""),
            "content_length": self.headers.get("Content-Length", ""),
            "content_type": self.headers.get("Content-Type", ""),
            "body": body_text,
        }
        with self.server.log_lock:
            with open(self.server.log_path, "a", encoding="utf-8") as f:
                f.write(json.dumps(rec, ensure_ascii=False) + "\n")

    def _reply(self, status, body, ctype="text/plain; charset=utf-8"):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            if body:
                self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.close_connection = True

    def do_GET(self):
        self._record("")
        path = self.path.split("?", 1)[0]
        if path == "/hello":
            self._reply(200, HELLO_BODY)
        elif path == "/big":
            self._reply(200, BIG_BODY, "application/octet-stream")
        elif path == "/empty":
            self._reply(200, b"")
        else:
            self._reply(404, b"not found\n")

    def do_POST(self):
        try:
            n = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            n = 0
        data = self.rfile.read(n) if n > 0 else b""
        self._record(data.decode("utf-8", "replace"))
        path = self.path.split("?", 1)[0]
        if path == "/echo":
            self._reply(200, data)
        else:
            self._reply(404, b"not found\n")


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 64


def main():
    ap = argparse.ArgumentParser(description="local HTTP/1.1 server for spikes/net")
    ap.add_argument("--port", type=int, default=0, help="0 = ephemeral")
    ap.add_argument("--bind", default="127.0.0.1")
    ap.add_argument("--log", default="", help="JSONL request log path")
    args = ap.parse_args()
    srv = Server((args.bind, args.port), Handler)
    srv.log_path = args.log
    srv.log_lock = threading.Lock()
    if args.log:
        open(args.log, "w", encoding="utf-8").close()
    sys.stdout.write("PORT=%d\n" % srv.server_address[1])
    sys.stdout.flush()
    try:
        srv.serve_forever(poll_interval=0.05)
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()
