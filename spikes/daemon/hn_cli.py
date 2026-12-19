#!/usr/bin/env python3
"""M3 agent CLI subset (talks to daemon.py Unix socket JSON-lines).

Not the C99 `hn` binary; command names/args are a practical subset:
  hn_cli.py ping
  hn_cli.py list
  hn_cli.py open <id> <path> [--w W] [--h H] [--app-root DIR]   (C99-style; also: open <path> --id ID)
  hn_cli.py event <id> [<kind>] [--kind K] [--x X] [--y Y] [--dx DX] [--dy DY] [--target T]
  hn_cli.py shot <id> <path>
  hn_cli.py text <id> [element] [--element E]
  hn_cli.py dom <id>
  hn_cli.py stats <id>
  hn_cli.py eval <id> <js>   (M3 subset: expression subset)
  hn_cli.py dump <id>        (approx paint op count)
  hn_cli.py persist <id> <path> [--instructions T]
  hn_cli.py restore <path> [--id ID]
  hn_cli.py applets
  hn_cli.py applet-remove <name>
  hn_cli.py close <id>
  hn_cli.py update <id> <file> [--css <file>]
  hn_cli.py resident <id> <file> [--w W] [--h H]
"""
import argparse, json, os, socket, ssl, sys
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DEFAULT_SOCK = os.path.expanduser("~/.html-native/hn-daemon.sock")

def call(sock_path, req, tls_ca=None, tls_insecure=False):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sock_path)
    if tls_ca or tls_insecure:
        if tls_insecure:
            ctx = ssl._create_unverified_context()
        else:
            ctx = ssl.create_default_context(cafile=tls_ca)
            ctx.check_hostname = False
        s = ctx.wrap_socket(s, server_hostname="localhost")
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
    ap.add_argument("--tls-ca", default=os.environ.get("HN_DAEMON_TLS_CA", ""))
    ap.add_argument("--tls-insecure", action="store_true")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("ping")
    sub.add_parser("list")
    p = sub.add_parser("open"); p.add_argument("a"); p.add_argument("b", nargs="?"); p.add_argument("--id"); p.add_argument("--w", type=int, default=None); p.add_argument("--h", type=int, default=None); p.add_argument("--app-root", default="examples"); p.add_argument("--window", action="store_true"); p.add_argument("--css", default="")
    p = sub.add_parser("event"); p.add_argument("id"); p.add_argument("kind", nargs="?"); p.add_argument("--kind", dest="kind_opt", default=""); p.add_argument("--x", type=float, default=0); p.add_argument("--y", type=float, default=0); p.add_argument("--dx", type=float, default=0); p.add_argument("--dy", type=float, default=0); p.add_argument("--target", default="")
    p = sub.add_parser("shot"); p.add_argument("id"); p.add_argument("path")
    p = sub.add_parser("text"); p.add_argument("id"); p.add_argument("element", nargs="?", default=""); p.add_argument("--element", dest="element_opt", default="")
    p = sub.add_parser("dom"); p.add_argument("id")
    p = sub.add_parser("stats"); p.add_argument("id")
    p = sub.add_parser("eval"); p.add_argument("id"); p.add_argument("js")
    p = sub.add_parser("dump"); p.add_argument("id")
    p = sub.add_parser("persist"); p.add_argument("id"); p.add_argument("path"); p.add_argument("--instructions", default="")
    p = sub.add_parser("restore"); p.add_argument("path"); p.add_argument("--id", default="")
    sub.add_parser("applets")
    p = sub.add_parser("applet-remove"); p.add_argument("name")
    p = sub.add_parser("close"); p.add_argument("id")
    p = sub.add_parser("update"); p.add_argument("id"); p.add_argument("file"); p.add_argument("--css", default="")
    p = sub.add_parser("resident"); p.add_argument("id"); p.add_argument("file"); p.add_argument("--w", type=int, default=360); p.add_argument("--h", type=int, default=180)
    a = ap.parse_args()
    if a.cmd == "ping": req = {"op": "ping"}
    elif a.cmd == "list": req = {"op": "list"}
    elif a.cmd == "open":
        # C99 风格: hn open <id> <file>；也支持 hn open <file> --id <id>
        if a.b is not None:
            app_id, path = a.a, a.b
        else:
            app_id, path = a.id, a.a
        if path == "-":
            # C99 管道用法: cat foo.html | hn open -
            html = sys.stdin.read()
            req = {"op": "open", "html": html, "app_root": a.app_root}
        else:
            req = {"op": "open", "path": path, "app_root": a.app_root}
        if a.w is not None: req["w"] = a.w
        if a.h is not None: req["h"] = a.h
        if app_id and app_id != "-": req["id"] = app_id
        if a.css:
            try:
                with open(a.css, encoding="utf-8") as f:
                    req["css"] = f.read()
            except Exception:
                pass
    if a.cmd == "open" and a.window: req["window"] = 1
    elif a.cmd == "event":
        kind = a.kind if a.kind else a.kind_opt
        req = {"op": "event", "id": a.id, "kind": kind, "x": a.x, "y": a.y, "dx": a.dx, "dy": a.dy}
        if a.target: req["target"] = a.target
    elif a.cmd == "shot": req = {"op": "shot", "id": a.id, "path": a.path}
    elif a.cmd == "text": req = {"op": "text", "id": a.id, "element": a.element or a.element_opt}
    elif a.cmd == "dom": req = {"op": "dom", "id": a.id}
    elif a.cmd == "stats": req = {"op": "stats", "id": a.id}
    elif a.cmd == "eval": req = {"op": "eval", "id": a.id, "js": a.js}
    elif a.cmd == "dump": req = {"op": "dump", "id": a.id}
    elif a.cmd == "persist":
        req = {"op": "persist", "id": a.id, "path": a.path}
        if a.instructions: req["instructions"] = a.instructions
    elif a.cmd == "restore":
        req = {"op": "restore", "path": a.path}
        if a.id: req["id"] = a.id
    elif a.cmd == "applets":
        req = {"op": "applets"}
    elif a.cmd == "applet-remove":
        req = {"op": "applet-remove", "name": a.name}
    elif a.cmd == "close": req = {"op": "close", "id": a.id}
    elif a.cmd == "update":
        req = {"op": "update", "id": a.id, "path": a.file}
        if a.css:
            try:
                with open(a.css, encoding="utf-8") as fh:
                    req["css"] = fh.read()
            except Exception:
                pass
    elif a.cmd == "resident": req = {"op": "resident", "id": a.id, "file": a.file, "w": a.w, "h": a.h}
    if a.cmd == "open" and a.id: req["id"] = a.id
    if a.token:
        req["token"] = a.token
    r = call(a.socket, req, a.tls_ca or None, a.tls_insecure)
    print(json.dumps(r, ensure_ascii=False))
    sys.exit(0 if r.get("ok") else 1)

if __name__ == "__main__":
    main()
