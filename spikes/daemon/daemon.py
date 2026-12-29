#!/usr/bin/env python3
"""Multi-app daemon supervisor (Unix socket JSON-lines).

One `hn-host` child per app (headless `--daemon` or real `--window`). Ops:
- ping / list / shutdown.
- open / update / close: page from `path` or inline `html` (written under
  STATE_DIR/apps), optional `css`/`css_path`, `w`/`h`, `app_root`, `allow_host`,
  `window`/`headless`, applet slots, resident specs.
- event / shot / text / dom / stats / eval / dump: proxied to the child's stdin
  JSON-lines (event: click/move/down/up/scroll/text/input/change/ime/key).
- a2ui / a2ui_poll: A2UI v0.9.1 messages via a2ui_adapter; persist / restore:
  signed .hnapp capsule subset; applets / applet-remove: applet slot registry;
  resident: apps that survive daemon restart.
- Optional auth: shared token (--token / HN_DAEMON_TOKEN), peer uid
  (--same-uid / --peer-uid), TLS-encrypted socket (--tls-cert/--tls-key),
  capsule HMAC (--capsule-key). Runtime state lives under ~/.html-native/state
  (override HN_STATE_DIR); the install tree is never written to.
"""
import argparse, ctypes, hashlib, hmac, json, os, re, select, signal, socket, ssl, struct, subprocess, sys, threading, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'a2ui'))
from a2ui_adapter import A2UIAdapter, A2UIError

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
HOST = os.environ.get("HN_HOST", os.path.join(ROOT, "host/build/hn-host"))
ENGINE = os.environ.get("HN_ENGINE", os.path.join(ROOT, "engine/_build/wasm/release/build/cmd/engine/engine.wasm"))
# Runtime state (resident registry, per-app extra CSS, restored pages) lives under the
# user's state dir, never the install tree: a release bundle may be installed read-only.
STATE_DIR = os.environ.get("HN_STATE_DIR") or os.path.join(os.path.expanduser("~"), ".html-native", "state")

def _safe_name(s):
    """App ids / applet names become file names under STATE_DIR/apps or ~/.html-native/applets:
    reject empty, dot names, path separators and NUL so a request cannot escape those dirs."""
    return isinstance(s, str) and bool(s) and s not in (".", "..") and "/" not in s and "\0" not in s

class App:
    def __init__(self, app_id, path, w, h, app_root, allow_host, inline=False, window=False, extra_css=None):
        self.id = app_id
        self.path = path
        self.w, self.h = w, h
        self.app_root = app_root
        self.allow = allow_host
        self.inline = inline
        self.window = window
        self.extra_css = extra_css
        self.history = []
        try:
            self.mtime = os.path.getmtime(path)
        except Exception:
            self.mtime = 0.0
        if window:
            cmd = [HOST, "--window", "--ipc", "--page", path, "--app-root", app_root, "--wasm", ENGINE,
                   "--width", str(w), "--height", str(h), "--timeout-ms", "0"]
        else:
            cmd = [HOST, "--daemon", "--page", path, "--app-root", app_root, "--wasm", ENGINE,
                   "--width", str(w), "--height", str(h), "--timeout-ms", "0"]
        if allow_host:
            cmd += ["--allow-host", allow_host]
        if extra_css:
            cmd += ["--extra-css", extra_css]
        self.proc = subprocess.Popen(cmd, cwd=ROOT, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, text=True, bufsize=1)
        self.pid = self.proc.pid
        self.ready = False
    def send(self, obj):
        self.proc.stdin.write(json.dumps(obj) + "\n"); self.proc.stdin.flush()
    def recv(self, timeout=5.0):
        # Read via os.read on binary fd with our own line buffer to avoid TextIOWrapper
        # prefetching multiple lines past select() and misaligning responses.
        if not hasattr(self, "_rbuf"):
            self._rbuf = b""
        fd = self.proc.stdout.fileno()
        deadline = time.time() + timeout
        while b"\n" not in self._rbuf:
            rem = deadline - time.time()
            if rem <= 0:
                return {"ok": False, "error": "child timeout"}
            r, _, _ = select.select([fd], [], [], rem)
            if not r:
                return {"ok": False, "error": "child timeout"}
            chunk = os.read(fd, 65536)
            if not chunk:
                return {"ok": False, "error": "child closed"}
            self._rbuf += chunk
        line, self._rbuf = self._rbuf.split(b"\n", 1)
        line = line.decode("utf-8", "replace")
        try:
            return json.loads(line)
        except Exception:
            return {"ok": False, "error": "bad child json"}
    def reload(self, reload_path, css_path=None, preserve_values=True):
        msg = {"op": "reload", "path": reload_path, "preserve_values": 1 if preserve_values else 0}
        if css_path is not None:
            msg["css_path"] = css_path
        self.send(msg)
        r = self.recv(timeout=15.0)
        self.ready = r.get("ok") is True
        return r
    def ping(self):
        self.send({"op": "ping"})
        r = self.recv(8.0)
        self.ready = r.get("ok") is True
        return r
    def close(self):
        try:
            self.send({"op": "close"})
            self.recv(0.5)
        except Exception:
            pass
        try:
            self.proc.wait(timeout=1.2)
        except Exception:
            self.proc.kill()
            try: self.proc.wait(timeout=1.0)
            except Exception: pass

def peer_uid_of(conn):
    """Best-effort Unix peer uid (macOS getpeereid / Linux SO_PEERCRED)."""
    try:
        if sys.platform == "darwin":
            libc = ctypes.CDLL("libc.dylib", use_errno=True)
            uid = ctypes.c_uint()
            gid = ctypes.c_uint()
            rc = libc.getpeereid(conn.fileno(), ctypes.byref(uid), ctypes.byref(gid))
            if rc == 0:
                return int(uid.value)
            return None
        if sys.platform.startswith("linux"):
            data = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
            pid, uid, gid = struct.unpack("iII", data)
            return int(uid)
    except Exception:
        return None
    return None

class Daemon:
    def __init__(self, sock_path, default_app_root="examples", default_allow=None, token=None, peer_uid=None, same_uid=False, tls_cert=None, tls_key=None, capsule_key=None):
        self.apps = {}
        self.default_app_root = default_app_root
        self.default_allow = default_allow
        self.sock_path = sock_path
        self.token = token or os.environ.get("HN_DAEMON_TOKEN") or None
        self.peer_uid = peer_uid
        self.same_uid = same_uid
        self.capsule_key = capsule_key or os.environ.get("HN_CAPSULE_KEY") or None
        self.tls_ctx = None
        if tls_cert and tls_key:
            self.tls_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self.tls_ctx.load_cert_chain(tls_cert, tls_key)
        self.lock = threading.Lock()
        self.shutdown_requested = False
        os.makedirs(os.path.join(STATE_DIR, "apps"), exist_ok=True)
        self.resident_path = os.environ.get("HN_RESIDENT_FILE") or os.path.join(STATE_DIR, "resident.json")
        self.resident = {}  # id -> {file,w,h,app_root,allow_host}
        self._load_resident()

    def _load_resident(self):
        try:
            with open(self.resident_path, "r", encoding="utf-8") as f:
                self.resident = json.load(f)
        except Exception:
            self.resident = {}

    def _save_resident(self):
        os.makedirs(os.path.dirname(self.resident_path), exist_ok=True)
        with open(self.resident_path, "w", encoding="utf-8") as f:
            json.dump(self.resident, f)

    def _spawn_resident(self, app_id, spec):
        try:
            window = bool(spec.get("window", 0))
            a = App(app_id, spec["file"], int(spec.get("w", 360)), int(spec.get("h", 180)),
                    spec.get("app_root") or self.default_app_root,
                    spec.get("allow_host") or self.default_allow, False, window)
            if window:
                time.sleep(0.35)
                if a.proc.poll() is not None:
                    return False
            elif not a.ping().get("ok"):
                a.close(); return False
            self.apps[app_id] = a
            return True
        except Exception:
            return False

    @staticmethod
    def _applets_dir():
        return os.path.join(os.path.expanduser("~"), ".html-native", "applets")

    def _scan_applets(self):
        out = []
        d = self._applets_dir()
        try:
            for fn in sorted(os.listdir(d)):
                if not fn.endswith(".json"):
                    continue
                try:
                    with open(os.path.join(d, fn), encoding="utf-8") as f:
                        v = json.load(f)
                    if isinstance(v, dict):
                        if "name" not in v:
                            v["name"] = fn[:-5]
                        out.append(v)
                except Exception:
                    pass
        except Exception:
            pass
        return out

    @staticmethod
    def _store_path():
        return os.path.join(os.path.expanduser("~"), ".html-native", "store", "default.json")

    @staticmethod
    def _canonical_capsule(cap):
        payload = {k: v for k, v in cap.items() if k != "sig"}
        return json.dumps(payload, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")

    def _read_app_css(self, a):
        parts = []
        if a.inline:
            side = os.path.splitext(a.path)[0] + ".css"
            try:
                with open(side, encoding="utf-8") as f:
                    parts.append(f.read())
            except Exception:
                pass
        if a.extra_css:
            try:
                with open(a.extra_css, encoding="utf-8") as f:
                    parts.append(f.read())
            except Exception:
                pass
        return "\n".join(parts)

    @staticmethod
    def _capabilities(html):
        caps = []
        for m in re.finditer(r'id=["\']([^"\']+)["\']', html):
            caps.append({"id": m.group(1)})
        triggers = re.findall(r'hx-(get|post|trigger|target)=["\']([^"\']+)["\']', html)
        return {"ids": caps, "hx": [{"attr": a, "value": v} for a, v in triggers]}

    def _record_history(self, app_id, op, **kw):
        a = self.apps.get(app_id)
        if a is not None:
            a.history.append({"op": op, "t": time.time(), **kw})
            if len(a.history) > 200:
                a.history = a.history[-200:]

    def handle(self, req):
        op = req.get("op")
        if self.token and op != "ping" and req.get("token") != self.token:
            return {"ok": False, "error": "unauthorized"}
        if op == "a2ui_validate":
            if not hasattr(self, "_a2ui_adapter"):
                return {"ok": False, "error": "no A2UI surfaces yet"}
            return self._a2ui_adapter.validate_surface(str(req.get("surfaceId") or ""))
        if op == "a2ui_sync":
            if not hasattr(self, "_a2ui_adapter"):
                return {"ok": False, "error": "no A2UI surfaces yet"}
            sid = req.get("surfaceId")
            ok = self._a2ui_adapter.sync_data_model(sid)
            return {"ok": ok, "surfaceId": sid, "dataModel": self._a2ui_adapter.surfaces[sid].data_model if ok else None}
        if op in ("a2ui", "a2ui_poll"):
            if not hasattr(self, "_a2ui_adapter"):
                self._a2ui_adapter = A2UIAdapter(lambda req: self.handle(req), default_window=False)
            if op == "a2ui_poll":
                acts = self._a2ui_adapter.drain_actions()
                out = {"ok": True, "messages": acts, "count": len(acts)}
                return out
            msgs = req.get("messages")
            try:
                if isinstance(msgs, list):
                    res = self._a2ui_adapter.handle_batch(msgs)
                    # Also drain actions after batch? Only if explicitly requested via drain:true
                    return {"ok": True, "results": res, "surfaces": len(self._a2ui_adapter.surfaces)}
                m = req.get("message")
                r = self._a2ui_adapter.handle_message(m if m is not None else req.get("a2ui"))
                return {"ok": True, "result": r}
            except A2UIError as e:
                return {"ok": False, "error": str(e)}
        if op == "a2ui_drain":
            # Internal: forward drain to the specific app's child host so surface's outbox is isolated.
            app_id = req.get("id")
            a = self.apps.get(app_id)
            if not a:
                return {"ok": False, "error": "unknown app id"}
            a.send({"op": "poll_actions"})
            r = a.recv(5.0)
            return r
        if op == "shutdown":
            self.shutdown_requested = True
            return {"ok": True, "shutdown": True}
        if op == "ping":
            return {"pid": os.getpid(), "ok": True, "engine": "moonbit", "impl": "moonbit-wasm-daemon", "surfaces": ["headless", "window"], "apps": len(self.apps)}
        if op == "list":
            return {"ok": True, "apps": [{"id": a.id, "kind": "window" if a.window else "headless", "w": a.w, "h": a.h, "pid": a.pid} for a in self.apps.values()]}
        if op == "open":
            app_id = req.get("id") or ("app%d" % (len(self.apps) + 1))
            if not _safe_name(app_id):
                return {"ok": False, "error": "invalid app id: must be non-empty and contain no '/'"}
            if app_id in self.apps:
                return {"ok": False, "error": "duplicate id"}
            path = req.get("path")
            html = req.get("html")
            inline = False
            if not path:
                if html is None:
                    return {"ok": False, "error": "open: path or html required"}
                inline = True
                apps_dir = os.path.join(STATE_DIR, "apps")
                os.makedirs(apps_dir, exist_ok=True)
                path = os.path.join(apps_dir, app_id + ".html")
                with open(path, "w", encoding="utf-8") as f:
                    f.write(html)
                css = req.get("css")
                if css is None and req.get("css_path"):
                    try:
                        with open(req["css_path"], encoding="utf-8") as cf: css = cf.read()
                    except Exception: pass
                if css is not None:
                    with open(os.path.join(apps_dir, app_id + ".css"), "w", encoding="utf-8") as f:
                        f.write(css)
            elif not os.path.isfile(path):
                return {"ok": False, "error": "open: file not found: %s" % path}
            applet_name = None
            try:
                with open(path, encoding="utf-8") as f:
                    page0 = f.read()
                m0 = re.search(r'<meta[^>]*name=["\']hn-applet["\'][^>]*content=["\']([^"\']+)["\']', page0)
                if m0:
                    applet_name = m0.group(1)
                else:
                    m0 = re.search(r'<meta[^>]*content=["\']([^"\']+)["\'][^>]*name=["\']hn-applet["\']', page0)
                    if m0: applet_name = m0.group(1)
                if applet_name and not _safe_name(applet_name):
                    applet_name = None
            except Exception:
                pass
            slot0 = {}
            if applet_name:
                try:
                    with open(os.path.join(self._applets_dir(), applet_name + ".json"), encoding="utf-8") as f:
                        slot0 = json.load(f)
                except Exception:
                    slot0 = {}
            w = int(req.get("w", slot0.get("w", 360))); h = int(req.get("h", slot0.get("h", 180)))
            app_root = req.get("app_root") or self.default_app_root
            allow = req.get("allow_host") or self.default_allow
            # C99 兼容：window:1 或 headless:0 都开真窗
            window = bool(req.get("window", 0)) or (req.get("headless", 1) == 0)
            extra_css = None
            if req.get("css") and not inline:
                os.makedirs(os.path.join(STATE_DIR, "apps"), exist_ok=True)
                extra_css = os.path.join(STATE_DIR, "apps", app_id + ".extra.css")
                with open(extra_css, "w", encoding="utf-8") as f:
                    f.write(req["css"])
            try:
                a = App(app_id, path, w, h, app_root, allow, inline, window, extra_css)
            except Exception as e:
                return {"ok": False, "error": "spawn failed: %s" % e}
            if window:
                time.sleep(0.35)
                if a.proc.poll() is not None:
                    return {"ok": False, "error": "window child exited early"}
                self.apps[app_id] = a
                self._record_history(app_id, "open", kind="window", w=w, h=h)
                out = {"ok": True, "id": app_id, "kind": "window", "w": w, "h": h, "pid": a.pid}
                try:
                    if applet_name:
                        adir = self._applets_dir(); os.makedirs(adir, exist_ok=True)
                        slot_data = {"name": applet_name, "id": app_id, "appId": app_id, "lastSeen": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                                     "w": w, "h": h, "kind": "window", "path": path}
                        x = req.get("x", slot0.get("x")); y = req.get("y", slot0.get("y"))
                        if x is not None: slot_data["x"] = x
                        if y is not None: slot_data["y"] = y
                        with open(os.path.join(adir, applet_name + ".json"), "w", encoding="utf-8") as f:
                            json.dump(slot_data, f, ensure_ascii=False)
                        out["applet"] = applet_name
                except Exception:
                    pass
                return out
            r = a.ping()
            if not r.get("ok"):
                a.close()
                return {"ok": False, "error": "child ping failed: %s" % r.get("error")}
            self.apps[app_id] = a
            self._record_history(app_id, "open", kind="headless", w=w, h=h)
            out = {"ok": True, "id": app_id, "kind": "headless", "w": w, "h": h, "pid": a.pid}
            try:
                if applet_name:
                    adir = self._applets_dir()
                    os.makedirs(adir, exist_ok=True)
                    slot_data = {"name": applet_name, "id": app_id, "appId": app_id, "lastSeen": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                                 "w": w, "h": h, "kind": "headless", "path": path}
                    x = req.get("x", slot0.get("x"))
                    y = req.get("y", slot0.get("y"))
                    if x is not None: slot_data["x"] = x
                    if y is not None: slot_data["y"] = y
                    with open(os.path.join(adir, applet_name + ".json"), "w", encoding="utf-8") as f:
                        json.dump(slot_data, f, ensure_ascii=False)
                    out["applet"] = applet_name
            except Exception:
                pass
            return out
        if op == "update":
            app_id = req.get("id")
            a = self.apps.get(app_id)
            if not a:
                return {"ok": False, "error": "unknown app id"}
            # 同进程/同窗口真热更（保留进程 pid、窗口句柄与同名表单值）；失败才回退重启式兜底。
            if "html" in req:
                if a.inline and os.path.isfile(a.path):
                    reload_path = a.path
                else:
                    apps_dir = os.path.join(STATE_DIR, "apps")
                    os.makedirs(apps_dir, exist_ok=True)
                    reload_path = os.path.join(apps_dir, "update_" + app_id + ".html")
                tmp_write = reload_path + ".tmp"
                with open(tmp_write, "w", encoding="utf-8") as f:
                    f.write(req["html"])
                os.replace(tmp_write, reload_path)
            elif "path" in req:
                reload_path = req["path"]
                if not os.path.isfile(reload_path):
                    return {"ok": False, "error": "update: file not found: %s" % reload_path}
            else:
                return {"ok": False, "error": "update: html or path required"}
            extra_css = a.extra_css
            if "css_path" in req and "css" not in req:
                try:
                    with open(req["css_path"], encoding="utf-8") as cf: req = dict(req, css=cf.read())
                except Exception: pass
            if "css" in req:
                os.makedirs(os.path.join(STATE_DIR, "apps"), exist_ok=True)
                extra_css = os.path.join(STATE_DIR, "apps", app_id + ".extra.css")
                with open(extra_css, "w", encoding="utf-8") as f:
                    f.write(req["css"])
            pid_before = a.pid
            r = None
            try:
                r = a.reload(reload_path, extra_css or "", preserve_values=bool(req.get("preserve_values", True)))
            except Exception as e:
                r = {"ok": False, "error": str(e)}
            if r.get("ok") and r.get("reloaded"):
                a.path = reload_path
                a.inline = True if "html" in req else False
                if a.inline and "path" not in req and os.path.abspath(reload_path) == os.path.abspath(a.path):
                    a.inline = True
                a.extra_css = extra_css
                a.history = a.history if hasattr(a, "history") else []
                try: a.mtime = os.path.getmtime(a.path)
                except Exception: pass
                self._record_history(app_id, "update", in_place=True)
                out = {"ok": True, "reloaded": True, "in_place": True, "id": app_id,
                       "pid": a.pid, "same_process": a.pid == pid_before}
                if a.window:
                    out["window"] = True
                return out
            # Fallback: respawn if in-place reload failed (e.g. child crashed).
            was_window = a.window
            a.close()
            na = App(app_id, reload_path, a.w, a.h, a.app_root, a.allow, True, was_window, extra_css)
            if was_window:
                time.sleep(0.35)
            else:
                na.ping()
            na.history = a.history if hasattr(a, "history") else []
            self.apps[app_id] = na
            self._record_history(app_id, "update", in_place=False)
            out = {"ok": True, "reloaded": True, "in_place": False, "id": app_id, "pid": na.pid, "same_process": False}
            if was_window:
                out["window"] = True
            return out
        if op in ("event", "shot", "text", "dom", "stats", "eval", "dump"):
            app_id = req.get("id")
            a = self.apps.get(app_id)
            if not a:
                return {"ok": False, "error": "unknown app id"}
            if op == "shot" and req.get("path"):
                try:
                    pdir = os.path.dirname(os.path.abspath(os.path.expanduser(req["path"])))
                    if pdir: os.makedirs(pdir, exist_ok=True)
                except Exception:
                    pass
            a.send(req)
            resp = a.recv(10.0)
            if op == "event":
                self._record_history(app_id, "event", kind=req.get("kind"), target=req.get("target", ""))
            return resp
        if op == "applets":
            return {"ok": True, "applets": self._scan_applets()}
        if op == "applet-remove":
            name = req.get("name")
            if not name:
                return {"ok": False, "error": "applet-remove: name required"}
            if not _safe_name(name):
                return {"ok": False, "error": "applet-remove: invalid applet name"}
            p = os.path.join(self._applets_dir(), name + ".json")
            try:
                os.unlink(p)
            except FileNotFoundError:
                return {"ok": False, "error": "applet-remove: unknown slot"}
            except Exception as e:
                return {"ok": False, "error": "applet-remove: %s" % e}
            return {"ok": True, "removed": name}
        if op == "persist":
            app_id = req.get("id")
            a = self.apps.get(app_id)
            if not a:
                return {"ok": False, "error": "unknown app id"}
            path = req.get("path")
            if not path:
                return {"ok": False, "error": "persist: path required"}
            path = os.path.expanduser(path)
            try:
                with open(a.path, encoding="utf-8") as f:
                    html = f.read()
            except Exception as e:
                return {"ok": False, "error": "persist: read html failed: %s" % e}
            instructions = req.get("instructions") or ("M3 capsule %s: open via restore; drive with event/text/shot; headless=%s" % (app_id, "no" if a.window else "yes"))
            kv = {}
            try:
                with open(self._store_path(), encoding="utf-8") as f:
                    v = json.load(f)
                    if isinstance(v, dict):
                        kv = v
            except Exception:
                pass
            applet_slot = None
            for sl in self._scan_applets():
                if sl.get("id") == app_id:
                    applet_slot = sl
                    break
            capsule = {
                "format": "hnapp-m3-subset",
                "formatVersion": 2,
                "version": 1,
                "createdAt": int(time.time()),
                "source": "wasm-daemon",
                "id": app_id,
                "kind": "window" if a.window else "headless",
                "w": a.w, "h": a.h,
                "app_root": a.app_root,
                "allow_host": a.allow or "",
                "html": html,
                "css": self._read_app_css(a),
                "instructions": instructions,
                "kv": kv,
                "capabilities": self._capabilities(html),
                "history": a.history,
            }
            if applet_slot:
                capsule["applet"] = applet_slot
            if self.capsule_key:
                capsule["sig"] = hmac.new(self.capsule_key.encode("utf-8"), self._canonical_capsule(capsule), hashlib.sha256).hexdigest()
            try:
                os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
                with open(path, "w", encoding="utf-8") as f:
                    json.dump(capsule, f, ensure_ascii=False, indent=1)
            except Exception as e:
                return {"ok": False, "error": "persist: write failed: %s" % e}
            return {"ok": True, "id": app_id, "path": path, "bytes": os.path.getsize(path)}
        if op == "restore":
            path = req.get("path")
            if not path:
                return {"ok": False, "error": "restore: path required"}
            try:
                with open(os.path.expanduser(path), encoding="utf-8") as f:
                    cap = json.load(f)
            except Exception as e:
                return {"ok": False, "error": "restore: read failed: %s" % e}
            if not isinstance(cap, dict) or "html" not in cap:
                return {"ok": False, "error": "restore: not an hnapp capsule"}
            if int(cap.get("formatVersion", 1)) > 2:
                return {"ok": False, "error": "restore: unsupported formatVersion"}
            if self.capsule_key:
                sig = cap.get("sig")
                if not sig:
                    return {"ok": False, "error": "restore: missing signature"}
                want = hmac.new(self.capsule_key.encode("utf-8"), self._canonical_capsule(cap), hashlib.sha256).hexdigest()
                if not hmac.compare_digest(str(sig), want):
                    return {"ok": False, "error": "restore: bad signature"}
            if isinstance(cap.get("applet"), dict) and cap["applet"].get("name"):
                if not _safe_name(cap["applet"]["name"]):
                    return {"ok": False, "error": "restore: invalid applet name"}
                try:
                    adir = self._applets_dir()
                    os.makedirs(adir, exist_ok=True)
                    with open(os.path.join(adir, cap["applet"]["name"] + ".json"), "w", encoding="utf-8") as f:
                        json.dump(cap["applet"], f, ensure_ascii=False)
                except Exception as e:
                    return {"ok": False, "error": "restore: write applet slot failed: %s" % e}
            if isinstance(cap.get("kv"), dict) and cap.get("kv"):
                try:
                    sp = self._store_path()
                    os.makedirs(os.path.dirname(sp), exist_ok=True)
                    with open(sp, "w", encoding="utf-8") as f:
                        json.dump(cap["kv"], f, ensure_ascii=False)
                except Exception as e:
                    return {"ok": False, "error": "restore: write kv failed: %s" % e}
            app_id = req.get("id") or cap.get("id") or ("res%d" % (len(self.apps) + 1))
            if not _safe_name(app_id):
                return {"ok": False, "error": "invalid app id: must be non-empty and contain no '/'"}
            if app_id in self.apps:
                return {"ok": False, "error": "duplicate id"}
            w = int(cap.get("w", 360)); h = int(cap.get("h", 180))
            app_root = cap.get("app_root") or self.default_app_root
            allow = cap.get("allow_host") or self.default_allow
            window = cap.get("kind") == "window"
            try:
                os.makedirs(os.path.join(STATE_DIR, "apps"), exist_ok=True)
                page_path = os.path.join(STATE_DIR, "apps", "restore_" + app_id + ".html")
                with open(page_path, "w", encoding="utf-8") as f:
                    f.write(cap["html"])
                if cap.get("css"):
                    with open(os.path.splitext(page_path)[0] + ".css", "w", encoding="utf-8") as f:
                        f.write(cap["css"])
                a = App(app_id, page_path, w, h, app_root, allow, True, window)
            except Exception as e:
                return {"ok": False, "error": "restore: spawn failed: %s" % e}
            if window:
                time.sleep(0.35)
                if a.proc.poll() is not None:
                    return {"ok": False, "error": "restore: window child exited early"}
            else:
                r = a.ping()
                if not r.get("ok"):
                    a.close(); return {"ok": False, "error": "restore: child ping failed: %s" % r.get("error")}
            self.apps[app_id] = a
            out = {"ok": True, "id": app_id, "restored": True, "kind": "window" if window else "headless", "w": w, "h": h, "pid": a.pid}
            return out
        if op == "close":
            app_id = req.get("id")
            a = self.apps.pop(app_id, None)
            if not a:
                return {"ok": False, "error": "unknown app id"}
            a.close()
            if app_id in self.resident:
                self.resident.pop(app_id, None)
                self._save_resident()
            return {"ok": True}
        if op == "resident":
            window = bool(req.get("window", 0)) or (req.get("headless", 1) == 0)
            app_id = req.get("id") or ("res%d" % (len(self.resident) + 1))
            if not _safe_name(app_id):
                return {"ok": False, "error": "invalid app id: must be non-empty and contain no '/'"}
            if app_id in self.apps:
                return {"ok": False, "error": "duplicate id"}
            file = req.get("file") or req.get("path")
            if not file:
                return {"ok": False, "error": "resident: file required"}
            applet_name = None
            try:
                with open(path, encoding="utf-8") as f:
                    page0 = f.read()
                m0 = re.search(r'<meta[^>]*name=["\']hn-applet["\'][^>]*content=["\']([^"\']+)["\']', page0)
                if m0:
                    applet_name = m0.group(1)
                else:
                    m0 = re.search(r'<meta[^>]*content=["\']([^"\']+)["\'][^>]*name=["\']hn-applet["\']', page0)
                    if m0: applet_name = m0.group(1)
                if applet_name and not _safe_name(applet_name):
                    applet_name = None
            except Exception:
                pass
            slot0 = {}
            if applet_name:
                try:
                    with open(os.path.join(self._applets_dir(), applet_name + ".json"), encoding="utf-8") as f:
                        slot0 = json.load(f)
                except Exception:
                    slot0 = {}
            w = int(req.get("w", slot0.get("w", 360))); h = int(req.get("h", slot0.get("h", 180)))
            app_root = req.get("app_root") or self.default_app_root
            allow = req.get("allow_host") or self.default_allow
            try:
                a = App(app_id, file, w, h, app_root, allow, False, window)
            except Exception as e:
                return {"ok": False, "error": "spawn failed: %s" % e}
            if window:
                time.sleep(0.35)
                if a.proc.poll() is not None:
                    return {"ok": False, "error": "window child exited early"}
            elif not a.ping().get("ok"):
                a.close(); return {"ok": False, "error": "child ping failed"}
            self.apps[app_id] = a
            self.resident[app_id] = {"file": file, "w": w, "h": h, "app_root": app_root, "allow_host": allow, "window": window}
            self._save_resident()
            return {"ok": True, "id": app_id, "kind": "window" if window else "headless", "resident": True, "w": w, "h": h, "pid": a.pid}
        return {"ok": False, "error": "unknown op"}

    def _serve_conn(self, conn):
        if self.same_uid or self.peer_uid is not None:
            want = os.getuid() if self.same_uid else int(self.peer_uid)
            got = peer_uid_of(conn)
            if got != want:
                try: conn.close()
                except Exception: pass
                return
        if self.tls_ctx is not None:
            try:
                conn = self.tls_ctx.wrap_socket(conn, server_side=True)
            except Exception:
                try: conn.close()
                except Exception: pass
                return
        f = conn.makefile("rwb", buffering=0)
        try:
            for raw in f:
                line = raw.decode("utf-8", "replace").strip()
                if not line:
                    continue
                try:
                    req = json.loads(line)
                    with self.lock:
                        resp = self.handle(req)
                except Exception as e:
                    resp = {"ok": False, "error": "bad request: %s" % e}
                f.write((json.dumps(resp, ensure_ascii=False, separators=(",", ":")) + "\n").encode())
        except Exception:
            pass
        finally:
            try: f.close()
            except Exception: pass
            conn.close()

    def _watch_loop(self, stop_evt):
        """Window hot reload: poll source file mtime; in-place reload (keeps pid/window/state)."""
        while not stop_evt.wait(0.4):
            with self.lock:
                for app_id, a in list(self.apps.items()):
                    if a.inline:
                        continue
                    try:
                        mt = os.path.getmtime(a.path)
                    except Exception:
                        continue
                    if mt <= a.mtime + 1e-6:
                        continue
                    a.mtime = mt
                    try:
                        r = a.reload(a.path, a.extra_css or "")
                        if not r.get("ok"):
                            self.apps.pop(app_id, None)
                            a.close()
                    except Exception:
                        self.apps.pop(app_id, None)
                        a.close()

    def serve(self):
        try:
            os.unlink(self.sock_path)
        except FileNotFoundError:
            pass
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(self.sock_path)
        try: os.chmod(self.sock_path, 0o600)
        except Exception: pass
        srv.listen(16)
        # 重开 resident 应用（后台异步恢复，不阻塞 socket accept 立即可用）
        def _restore_residents():
            for rid, spec in list(self.resident.items()):
                if self.shutdown_requested: break
                try: self._spawn_resident(rid, spec)
                except Exception as e: sys.stderr.write(f"resident restore error {rid}: {e}\n"); sys.stderr.flush()
        threading.Thread(target=_restore_residents, daemon=True).start()
        stop_evt = threading.Event()
        threading.Thread(target=self._watch_loop, args=(stop_evt,), daemon=True).start()
        signal.signal(signal.SIGINT, lambda *a: sys.exit(0))
        signal.signal(signal.SIGTERM, lambda *a: sys.exit(0))
        srv.settimeout(0.5)
        try:
            while not self.shutdown_requested:
                try:
                    conn, _ = srv.accept()
                except socket.timeout:
                    continue
                threading.Thread(target=self._serve_conn, args=(conn,), daemon=True).start()
        finally:
            stop_evt.set()
            with self.lock:
                for a in list(self.apps.values()):
                    a.close()
            srv.close()
            try: os.unlink(self.sock_path)
            except Exception: pass

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--socket", default=os.path.expanduser("~/.html-native/hn-daemon.sock"))
    ap.add_argument("--app-root", default="examples")
    ap.add_argument("--allow-host", default=None)
    ap.add_argument("--token", default=None, help="require token on all ops except ping (default $HN_DAEMON_TOKEN)")
    ap.add_argument("--same-uid", action="store_true", help="only accept peers with the daemon's uid (peer credential check)")
    ap.add_argument("--peer-uid", type=int, default=None, help="only accept peers with this uid (peer credential check)")
    ap.add_argument("--tls-cert", default=None, help="TLS server certificate (PEM) for encrypted Unix socket")
    ap.add_argument("--tls-key", default=None, help="TLS server private key (PEM)")
    ap.add_argument("--capsule-key", default=None, help="HMAC key for .hnapp capsule signing/verification (default $HN_CAPSULE_KEY)")
    args = ap.parse_args()
    os.makedirs(os.path.dirname(os.path.abspath(args.socket)), exist_ok=True)
    Daemon(args.socket, args.app_root, args.allow_host, args.token, args.peer_uid, args.same_uid, args.tls_cert, args.tls_key, args.capsule_key).serve()

if __name__ == "__main__":
    main()
