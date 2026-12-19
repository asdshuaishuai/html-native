#!/usr/bin/env python3
"""M3 agent CLI subset (talks to daemon.py Unix socket JSON-lines).

Not the C99 `hn` binary; command names/args are a practical subset:
  hn_cli.py ping
  hn_cli.py list
  hn_cli.py open <path> [--id ID] [--w W] [--h H] [--app-root DIR]
  hn_cli.py event <id> <kind> [--x X] [--y Y] [--dx DX] [--dy DY]
  hn_cli.py shot <id> <path>
  hn_cli.py text <id> [element]
  hn_cli.py dom <id>
  hn_cli.py stats <id>
  hn_cli.py eval <id> <js>   (M3 subset: arithmetic only)
  hn_cli.py close <id>
  hn_cli.py resident <id> <file> [--w W] [--h H]
"""
import argparse, json, os, socket, sys
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DEFAULT_SOCK = os.path.join(ROOT, "spikes/daemon/out/hn-m3.sock")

def call(sock_path, req):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sock_path)
    f = s.makefile("rwb", buffering=0)
    f.write((json.dumps(req) + "\n").encode())
    line = f.readline()
    f.close(); s.close()
    if not line:
        return {"ok": False, "error": "no response"}
    return json.loads(line)

def main():
    ap = argparse.ArgumentParser(description="M3 daemon CLI subset")
    ap.add_argument("--socket", default=os.environ.get("HN_SOCKET", DEFAULT_SOCK))
    ap.add_argument("--token", default=os.environ.get("HN_DAEMON_TOKEN", ""))
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("ping")
    sub.add_parser("list")
    p = sub.add_parser("open"); p.add_argument("path"); p.add_argument("--id"); p.add_argument("--w", type=int, default=360); p.add_argument("--h", type=int, default=180); p.add_argument("--app-root", default="examples"); p.add_argument("--window", action="store_true")
    p = sub.add_parser("event"); p.add_argument("id"); p.add_argument("kind"); p.add_argument("--x", type=float, default=0); p.add_argument("--y", type=float, default=0); p.add_argument("--dx", type=float, default=0); p.add_argument("--dy", type=float, default=0); p.add_argument("--target", default="")
    p = sub.add_parser("shot"); p.add_argument("id"); p.add_argument("path")
    p = sub.add_parser("text"); p.add_argument("id"); p.add_argument("element", nargs="?", default="")
    p = sub.add_parser("dom"); p.add_argument("id")
    p = sub.add_parser("stats"); p.add_argument("id")
    p = sub.add_parser("eval"); p.add_argument("id"); p.add_argument("js")
    p = sub.add_parser("close"); p.add_argument("id")
    p = sub.add_parser("resident"); p.add_argument("id"); p.add_argument("file"); p.add_argument("--w", type=int, default=360); p.add_argument("--h", type=int, default=180)
    a = ap.parse_args()
    if a.cmd == "ping": req = {"op": "ping"}
    elif a.cmd == "list": req = {"op": "list"}
    elif a.cmd == "open": req = {"op": "open", "path": a.path, "w": a.w, "h": a.h, "app_root": a.app_root}
    if a.cmd == "open" and a.window: req["window"] = 1
    elif a.cmd == "event": req = {"op": "event", "id": a.id, "kind": a.kind, "x": a.x, "y": a.y, "dx": a.dx, "dy": a.dy}
    if a.cmd == "event" and a.target: req["target"] = a.target
    elif a.cmd == "shot": req = {"op": "shot", "id": a.id, "path": a.path}
    elif a.cmd == "text": req = {"op": "text", "id": a.id, "element": a.element}
    elif a.cmd == "dom": req = {"op": "dom", "id": a.id}
    elif a.cmd == "stats": req = {"op": "stats", "id": a.id}
    elif a.cmd == "eval": req = {"op": "eval", "id": a.id, "js": a.js}
    elif a.cmd == "close": req = {"op": "close", "id": a.id}
    elif a.cmd == "resident": req = {"op": "resident", "id": a.id, "file": a.file, "w": a.w, "h": a.h}
    if a.cmd == "open" and a.id: req["id"] = a.id
    if a.token:
        req["token"] = a.token
    r = call(a.socket, req)
    print(json.dumps(r, ensure_ascii=False))
    sys.exit(0 if r.get("ok") else 1)

if __name__ == "__main__":
    main()
