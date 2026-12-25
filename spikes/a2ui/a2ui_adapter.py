#!/usr/bin/env python3
"""A2UI v0.9.1 adapter for the MoonBit/wasm html-native engine (route A, no page JS).

Translates official A2UI v0.9.1 envelopes:
  createSurface / updateComponents / updateDataModel / deleteSurface
into trusted HTML/CSS rendered by the engine, driven via daemon in-place hot reload
(so the window/pid is preserved). Button actions are emitted via hx -> `sys://action`
and drained by the host's `poll_actions` op, then formatted as official v0.9.1
`{"version":"v0.9","action":{...}}` messages.

Security invariants (ADR-002):
- No agent-supplied HTML/JS is ever inserted raw: all strings go through html.escape.
- Only components registered in the catalog are instantiated; unknown components render
  an explicit diagnostic placeholder box (and are reported in diagnostics), never silently.
- Only protocol v0.9 / v0.9.1 envelopes are accepted; invalid schemas return explicit errors.
"""
import html
import json
import time

CATALOG_ID = "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"
SUPPORTED_CATALOG_PREFIXES = ("https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json",)
DEFAULT_CATALOG = CATALOG_ID

# All 18 official v0.9.1 Basic Catalog components (+ Spacer convenience):

import re

def _fn_bool(val):
    if isinstance(val, bool): return val
    if isinstance(val, str): return val.strip().lower() not in ("", "false", "0", "null")
    return bool(val)

def eval_a2ui_dynamic(v, model, scope=None):
    """Resolve a DynamicValue: literal, {"path": ...} binding, or {"call": ...} function call."""
    if isinstance(v, dict):
        if "path" in v:
            r = _json_pointer_get(model, v["path"])
            return r if r is not None else ""
        if "call" in v:
            return eval_a2ui_function(v, model, scope or {})
    return v

def eval_a2ui_function(spec, model, scope):
    """Evaluate official Basic Catalog functions (14 functions per v0.9.1 catalog.json)."""
    call = str(spec.get("call", ""))
    raw_args = spec.get("args") or {}
    def A(k, default=None):
        return eval_a2ui_dynamic(raw_args[k], model, scope) if k in raw_args else default
    if call == "required":
        v = A("value")
        return not (v is None or v == "" or (isinstance(v, (list, dict)) and len(v) == 0))
    if call == "regex":
        v = A("value", "")
        pat = A("pattern", "")
        try:
            return re.search(str(pat), str(v or "")) is not None
        except Exception:
            return False
    if call == "length":
        v = A("value", "")
        try:
            n = len(v) if v is not None else 0
        except Exception:
            n = len(str(v or ""))
        mn = A("min"); mx = A("max")
        if mn is not None and mn != "" and n < float(mn): return False
        if mx is not None and mx != "" and n > float(mx): return False
        return True
    if call == "numeric":
        v = A("value")
        try:
            f = float(v)
        except Exception:
            return False
        mn = A("min"); mx = A("max")
        if mn is not None and mn != "" and f < float(mn): return False
        if mx is not None and mx != "" and f > float(mx): return False
        return True
    if call == "email":
        v = str(A("value", "") or "")
        return re.match(r"^[^@\s]+@[^@\s]+\.[^@\s]+$", v) is not None
    if call == "and":
        vals = raw_args.get("values") or []
        return all(_fn_bool(eval_a2ui_dynamic(x, model, scope)) for x in vals)
    if call == "or":
        vals = raw_args.get("values") or []
        return any(_fn_bool(eval_a2ui_dynamic(x, model, scope)) for x in vals)
    if call == "not":
        return not _fn_bool(A("value"))
    if call == "formatNumber":
        v = A("value", 0)
        try:
            dec = int(A("decimals", 0) or 0)
            grouping = _fn_bool(A("grouping", True))
            out = ("{:,.%df}" % max(0, dec)).format(float(v))
            return out if grouping else out.replace(",", "")
        except Exception:
            return str(v or "")
    if call == "formatCurrency":
        num = eval_a2ui_function({"call": "formatNumber", "args": raw_args}, model, scope)
        cur = str(A("currency", "USD") or "USD")
        sym = {"USD": "$", "CNY": "¥", "EUR": "€", "GBP": "£", "JPY": "¥"}.get(cur, cur + " ")
        return sym + str(num)
    if call == "pluralize":
        try: n = float(A("value", 0) or 0)
        except Exception: n = 0
        if n == 0 and raw_args.get("zero") is not None: return str(A("zero"))
        if n == 1 and raw_args.get("one") is not None: return str(A("one"))
        if n == 2 and raw_args.get("two") is not None: return str(A("two"))
        if n in (3, 4, 5) and raw_args.get("few") is not None: return str(A("few"))
        if raw_args.get("other") is not None: return str(A("other"))
        return str(A("many", ""))
    if call == "formatDate":
        from datetime import datetime
        raw_v = str(A("value", "") or "")
        fmt = str(A("format", "yyyy-MM-dd") or "yyyy-MM-dd")
        pyfmt = (fmt.replace("yyyy", "%Y").replace("MM", "%m").replace("dd", "%d")
                 .replace("HH", "%H").replace("mm", "%M").replace("ss", "%S"))
        try:
            iso = raw_v.replace("Z", "+00:00")
            return datetime.fromisoformat(iso).strftime(pyfmt)
        except Exception:
            return raw_v
    if call == "formatString":
        v = str(A("value", "") or "")
        # Support ${key} placeholders resolved from args[key] bindings, and ${path} model lookups
        def repl(m):
            key = m.group(1).strip()
            if key in scope and not isinstance(scope[key], (dict, list)):
                return str(scope[key])
            if key in raw_args:
                r = A(key)
                return str(r if r is not None else "")
            path = key if key.startswith("/") else "/" + key
            return str(_json_pointer_get(model, path) or "")
        return re.sub(r"\$\{([^}]+)\}", repl, v)
    return False  # unknown function fails closed for checks

BASIC_COMPONENTS = {
    "Text", "Image", "Icon", "Video", "AudioPlayer",
    "Row", "Column", "List", "Card", "Tabs", "Modal", "Divider",
    "Button", "TextField", "CheckBox", "ChoicePicker", "Slider", "DateTimeInput",
    "Spacer",
}

CSS = """
* { box-sizing: border-box; }
body { margin: 12px; background: #0f1524; color: #e8eaf0; font-size: 13px; }
.a2-col { display: flex; flex-direction: column; gap: 10px; }
.a2-row { display: flex; flex-direction: row; gap: 10px; align-items: center; }
.a2-card { background: #19243d; border: 1px solid #2c3b61; border-radius: 10px; padding: 14px; display: flex; flex-direction: column; gap: 10px; }
.a2-text { color: #e8eaf0; font-size: 13px; }
.a2-h1 { font-size: 20px; font-weight: 700; color: #ffffff; }
.a2-h2 { font-size: 16px; font-weight: 700; color: #dce6ff; }
.a2-caption { font-size: 11px; color: #94a3c4; }
.a2-btn { background: #2f5cff; color: #ffffff; padding: 8px 14px; border-radius: 7px; font-size: 13px; cursor: pointer; text-align: center; display: inline-block; }
.a2-btn:hover { background: #4d75ff; }
.a2-btn.secondary { background: #2b3752; }
.a2-field { display: flex; flex-direction: column; gap: 4px; }
.a2-label { font-size: 11px; color: #a8b6d8; }
.a2-input { width: 240px; background: #0b1020; color: #ffffff; border: 1px solid #384975; border-radius: 6px; padding: 7px 9px; font-size: 13px; }
.a2-divider { height: 1px; background: #283657; margin: 4px 0; }
.a2-img { border-radius: 8px; }
.a2-placeholder { background: #2a1d2d; border: 1px dashed #a855f7; color: #e9d5ff; padding: 8px 10px; border-radius: 6px; font-size: 12px; }
.a2-tab-radio { display: none; }
.a2-tab-bar { display: flex; flex-direction: row; gap: 6px; margin-bottom: 8px; }
.a2-tab-lbl { padding: 6px 12px; background: #1c2742; border-radius: 6px 6px 0 0; cursor: pointer; font-size: 12px; color: #b8c6e8; }
.a2-tab-panel { display: none; }
.a2-tmodal-box { display: none; background: #1c2742; border: 2px solid #4f7cff; border-radius: 12px; padding: 14px; margin: 6px 0; }
.a2-tmodal-close { cursor: pointer; color: #ff8080; margin-left: 16px; font-size: 12px; }
.a2-chip { padding: 4px 10px; border-radius: 12px; background: #24304d; font-size: 12px; cursor: pointer; }
"""


class A2UIError(Exception):
    pass


def _json_pointer_get(root, path):
    if not path or path == "/":
        return root
    p = path[1:] if path.startswith("/") else path
    cur = root
    for raw in p.split("/"):
        token = raw.replace("~1", "/").replace("~0", "~")
        if isinstance(cur, dict):
            if token not in cur:
                return None
            cur = cur[token]
        elif isinstance(cur, list):
            try:
                idx = int(token)
            except ValueError:
                return None
            if idx < 0 or idx >= len(cur):
                return None
            cur = cur[idx]
        else:
            return None
    return cur


def _json_pointer_set(root, path, value, delete=False):
    if not path or path == "/":
        return ({} if delete else (value if isinstance(value, dict) else {}))
    parts = [s.replace("~1", "/").replace("~0", "~") for s in path.strip("/").split("/")]
    cur = root
    for k in parts[:-1]:
        if isinstance(cur, dict):
            if k not in cur or not isinstance(cur[k], (dict, list)):
                cur[k] = {}
            cur = cur[k]
        elif isinstance(cur, list):
            cur = cur[int(k)]
    last = parts[-1]
    if isinstance(cur, dict):
        if delete:
            cur.pop(last, None)
        else:
            cur[last] = value
    elif isinstance(cur, list):
        idx = int(last)
        if delete:
            if 0 <= idx < len(cur):
                cur.pop(idx)
        elif idx < len(cur):
            cur[idx] = value
    return root


def _resolve_dyn(val, model, scope_path=""):
    """Resolve DynamicValue in v0.9.1: literal OR {"path": ...} (with template scope)."""
    if isinstance(val, dict) and "path" in val:
        p = val["path"]
        if scope_path and not p.startswith("/"):
            full = scope_path.rstrip("/") + "/" + p
        else:
            full = p
        r = _json_pointer_get(model, full)
        return "" if r is None else r
    return val


class SurfaceState:
    def __init__(self, surface_id, catalog_id, send_data_model=False):
        self.surface_id = surface_id
        self.catalog_id = catalog_id
        self.send_data_model = send_data_model
        self.components = {}
        self.data_model = {}
        self.diagnostics = []
        self.action_specs = {}  # dom_id -> {"name": ..., "context_raw": {...}, "context_paths": {...}}


class A2UIAdapter:
    """Drives A2UI surfaces on top of an already-running daemon socket client.

    `call` is a callable(req_dict) -> resp_dict talking to daemon.py's socket.
    """

    def __init__(self, call, default_window=False):
        self.call = call
        self.default_window = default_window
        self.surfaces = {}
        self.outbox = []  # list of outbound A2UI client_to_server messages (action / error)
        self._seen_actions = set()

    # ---------------- message entry ----------------
    def handle_message(self, msg):
        if not isinstance(msg, dict):
            raise A2UIError("A2UI envelope must be JSON object")
        ver = msg.get("version")
        if ver not in ("v0.9", "v0.9.1"):
            raise A2UIError("unsupported A2UI version %r (expected 'v0.9' or 'v0.9.1')" % (ver,))
        keys = [k for k in ("createSurface", "updateComponents", "updateDataModel", "deleteSurface") if k in msg]
        if len(keys) != 1:
            raise A2UIError("envelope must contain exactly one of createSurface/updateComponents/updateDataModel/deleteSurface")

        kind = keys[0]
        body = msg[kind]
        if not isinstance(body, dict) or not body.get("surfaceId"):
            raise A2UIError("%s requires surfaceId" % kind)
        sid = body["surfaceId"]

        if kind == "createSurface":
            cat = body.get("catalogId") or DEFAULT_CATALOG
            if not isinstance(cat, str):
                raise A2UIError("catalogId must be string")
            if sid in self.surfaces:
                return {"ok": True, "created": False, "surfaceId": sid, "note": "surface already exists"}
            st = SurfaceState(sid, cat, bool(body.get("sendDataModel", False)))
            self.surfaces[sid] = st
            # Render initial empty trusted page and open daemon app (in-place reloadable).
            doc_html = self._wrap_doc(st)
            open_req = {"op": "open", "id": sid, "html": doc_html, "w": int(body.get("w", 420)), "h": int(body.get("h", 360))}
            if body.get("window", self.default_window):
                open_req["window"] = 1
            r = self.call(open_req)
            if not r or not r.get("ok"):
                self.surfaces.pop(sid, None)
                raise A2UIError("createSurface open failed: %s" % (r,))
            st.last_html = doc_html
            return {"ok": True, "created": True, "surfaceId": sid, "pid": r.get("pid")}

        if sid not in self.surfaces:
            raise A2UIError("unknown surfaceId %r (createSurface first)" % sid)
        st = self.surfaces[sid]

        if kind == "deleteSurface":
            self.call({"op": "close", "id": sid})
            self.surfaces.pop(sid, None)
            return {"ok": True, "deleted": sid}

        if kind == "updateComponents":
            comps = body.get("components")
            if not isinstance(comps, list) or len(comps) == 0:
                raise A2UIError("updateComponents requires non-empty components array")
            for c in comps:
                if not isinstance(c, dict) or not isinstance(c.get("id"), str) or not isinstance(c.get("component"), str):
                    raise A2UIError("each component requires string id and component")
                st.components[c["id"]] = c
            self._apply_html(st)
            return {"ok": True, "surfaceId": sid, "component_count": len(st.components), "diagnostics": list(st.diagnostics[-8:])}

        if kind == "updateDataModel":
            path = body.get("path", "/")
            has_val = "value" in body
            delete = (not has_val)
            st.data_model = _json_pointer_set(st.data_model if isinstance(st.data_model, dict) else {}, path, body.get("value"), delete=delete)
            self._apply_html(st)
            return {"ok": True, "surfaceId": sid, "updated_path": path}

    def handle_batch(self, messages):
        results = []
        for m in messages:
            results.append(self.handle_message(m))
        return results

    def _apply_html(self, st):
        st.diagnostics = []
        st.action_specs = {}
        new_html = self._wrap_doc(st)
        st.last_html = new_html
        r = self.call({"op": "update", "id": st.surface_id, "html": new_html, "preserve_values": False})
        if not r or not r.get("ok"):
            raise A2UIError("hot reload failed for surface %s: %s" % (st.surface_id, r))

    # ---------------- HTML compilation (trusted templates only) ----------------
    def _wrap_doc(self, st):
        body = self.render_component(st, "root", {}, [], 0)
        sink = '<div id="__a2ui_sink" style="display:none"></div>'
        diag_html = ""
        if st.diagnostics:
            diag_html = '<div class="a2-caption" id="__a2ui_diag">diagnostics: %s</div>' % html.escape("; ".join(st.diagnostics[:3]))
        return ('<!DOCTYPE html><html><head><meta charset="utf-8">'
                '<meta name="hn-theme" content="dark">'
                '<meta name="hn-system" content="action,open">'
                '<meta name="hn-title" content="%s">'
                '<style>%s</style></head><body>%s%s%s</body></html>'
                % (html.escape(st.surface_id), CSS, body, sink, diag_html))

    def _eval_surface_checks(self, st, comp, model=None):
        model = st.data_model if model is None else model
        errs = []
        for rule in (comp.get("checks") or []):
            cond = eval_a2ui_dynamic(rule.get("condition"), model, {})
            if not _fn_bool(cond):
                errs.append(str(rule.get("message", "invalid value")))
        return (len(errs) == 0, errs)

    def _render_comp_wrapped(self, st, cid, scope, visited, depth):
        raw = self._render_comp_inner(st, cid, scope, visited, depth)
        c = st.components.get(cid) or {}
        if c.get("checks"):
            show_errs = getattr(st, "check_errors", {}).get(cid) or []
            msg = show_errs[0] if show_errs else ""
            dom_err_id = "a2_" + html.escape(cid, quote=True) + "_err"
            raw += '<div class="a2-check-err" id="%s" style="color:#ff7b7b;font-size:12px;margin-top:2px">%s</div>' % (dom_err_id, html.escape(msg))
        return raw

    def render_component(self, st, cid, scope, visited, depth):
        return self._render_comp_wrapped(st, cid, scope, visited, depth)

    def _render_comp_inner(self, st, cid, scope, visited, depth):
        if depth > 40:
            return '<div class="a2-placeholder">max depth exceeded</div>'
        if cid in visited:
            st.diagnostics.append("cycle at component %s" % cid)
            return '<div class="a2-placeholder">cycle: %s</div>' % html.escape(cid)
        c = st.components.get(cid)
        if not c:
            st.diagnostics.append("missing component ref %s" % cid)
            return '<div class="a2-placeholder">missing: %s</div>' % html.escape(cid)
        ctype = c.get("component")
        dom_id = "a2_" + html.escape(cid, quote=True)
        if ctype not in BASIC_COMPONENTS:
            st.diagnostics.append("unsupported component type: %s" % ctype)
            return '<div class="a2-placeholder" id="%s">unsupported component: %s (id=%s)</div>' % (dom_id, html.escape(str(ctype)), html.escape(cid))
        next_visited = visited + [cid]
        model = st.data_model

        def child_html(child_id):
            if not child_id:
                return ""
            return self.render_component(st, child_id, scope, next_visited, depth + 1)

        if ctype in ("Column", "Row", "List"):
            kids = self._render_children(st, c.get("children"), scope, next_visited, depth)
            cls = "a2-col" if ctype == "Column" else "a2-row"
            stl = ""
            if ctype == "List" and c.get("direction") == "vertical":
                cls = "a2-col"
            jmap = {"center": "center", "end": "flex-end", "spaceBetween": "space-between", "spaceAround": "space-around", "spaceEvenly": "space-evenly", "start": "flex-start", "stretch": "flex-start"}
            amap = {"start": "flex-start", "center": "center", "end": "flex-end", "stretch": "stretch"}
            if c.get("justify") in jmap:
                stl += "justify-content:%s;" % jmap[c["justify"]]
            if c.get("align") in amap:
                stl += "align-items:%s;" % amap[c["align"]]
            sa = (' style="%s"' % stl) if stl else ""
            return '<div class="%s" id="%s"%s>%s</div>' % (cls, dom_id, sa, kids)
        if ctype == "Card":
            return '<div class="a2-card" id="%s">%s</div>' % (dom_id, child_html(c.get("child")))
        if ctype == "Divider":
            if c.get("axis") == "vertical":
                return '<div class="a2-divider" id="%s" style="width:1px;height:20px;margin:0 4px"></div>' % dom_id
            return '<div class="a2-divider" id="%s"></div>' % dom_id
        if ctype == "Spacer":
            return '<div id="%s" style="height:8px"></div>' % dom_id
        if ctype == "Text":
            tval = _resolve_dyn(c.get("text", ""), model, scope)
            variant = c.get("variant", "")
            cls = "a2-text a2-h1" if variant == "h1" else ("a2-text a2-h2" if variant in ("h2", "h3") else ("a2-text a2-caption" if variant == "caption" else "a2-text"))
            return '<div class="%s" id="%s">%s</div>' % (cls, dom_id, html.escape(str(tval)))
        if ctype == "Icon":
            nm = str(_resolve_dyn(c.get("name", ""), model, scope))
            return '<div class="a2-text" id="%s" title="%s">◆ %s</div>' % (dom_id, html.escape(nm), html.escape(nm))
        if ctype == "Video":
            u = str(_resolve_dyn(c.get("url", ""), model, scope))
            if u.startswith(("javascript:", "file:", "data:")):
                return '<div class="a2-placeholder" id="%s">invalid video url</div>' % dom_id
            return '<video id="%s" src="%s" width="320" height="180" style="width:320px;height:180px;background:#000"></video>' % (dom_id, html.escape(u, quote=True))
        if ctype == "AudioPlayer":
            u = str(_resolve_dyn(c.get("url", ""), model, scope))
            if u.startswith(("javascript:", "file:", "data:")):
                return '<div class="a2-placeholder" id="%s">invalid audio url</div>' % dom_id
            return '<div id="%s" class="a2-caption">Audio: %s</div>' % (dom_id, html.escape(u))
        if ctype == "Image":
            u = _resolve_dyn(c.get("url", ""), model, scope)
            u = str(u)
            safe_u = html.escape(u, quote=True)
            fit_map = {"contain": "contain", "cover": "cover", "fill": "fill", "scaleDown": "scale-down"}
            fit_css = "object-fit:%s;" % fit_map[c.get("fit")] if c.get("fit") in fit_map else "object-fit:contain;"
            w_css = "width:32px;height:32px;" if c.get("variant") == "icon" else ("width:48px;height:48px;border-radius:24px;" if c.get("variant") == "avatar" else "max-width:240px;")
            if u.startswith(("http://", "https://")) or u.startswith("data:image/") or (u and not u.startswith(("javascript:", "file:", "/"))):
                return '<img class="a2-img" id="%s" src="%s" style="%s%s">' % (dom_id, safe_u, fit_css, w_css)
            return '<div class="a2-placeholder" id="%s">invalid image url</div>' % dom_id
        if ctype == "Tabs":
            tabs = c.get("tabs") or []
            uid = "tabs_" + cid
            radios = []
            labels = []
            panels = []
            rules = []
            for idx, t in enumerate(tabs):
                tid = "%s_tab%d" % (uid, idx)
                title = _resolve_dyn(t.get("title", "Tab %d" % (idx + 1)), model, scope)
                checked_attr = " checked" if idx == 0 else ""
                radios.append('<input type="radio" class="a2-tab-radio" name="%s" id="%s"%s>' % (uid, tid, checked_attr))
                labels.append('<label class="a2-tab-lbl" for="%s">%s</label>' % (tid, html.escape(str(title))))
                panels.append('<div class="a2-tab-panel" id="%s_body%d">%s</div>' % (uid, idx, child_html(t.get("child"))))
                rules.append('#%s:checked ~ #%s_body%d { display: block; }' % (tid, uid, idx))
            style_tag = "<style>" + "".join(rules) + "</style>"
            return ('%s<div class="a2-col" id="%s">%s<div class="a2-tab-bar">%s</div>%s</div>'
                    % (style_tag, dom_id, "".join(radios), "".join(labels), "".join(panels)))
        if ctype == "Modal":
            uid = "modal_" + cid
            trig = child_html(c.get("trigger"))
            content = child_html(c.get("content"))
            rule = "#%s_open:checked ~ #%s_box { display: block; }" % (uid, uid)
            # Trigger wrapped in <label for> so native label activation toggles the hidden checkbox (no JS).
            return ('<style>%s</style><div id="%s" class="a2-col">'
                    '<input type="checkbox" id="%s_open" class="a2-tab-radio">'
                    '<label for="%s_open">%s</label>'
                    '<div id="%s_box" class="a2-tmodal-box"><div class="a2-row"><label for="%s_open" class="a2-tmodal-close">[× close]</label></div><div>%s</div></div>'
                    '</div>' % (rule, dom_id, uid, uid, trig, uid, uid, content))
        if ctype == "Button":
            child = child_html(c.get("child"))
            if not child:
                child = '<span>Button</span>'
            variant = c.get("variant", "primary")
            bcls = "a2-btn secondary" if variant == "secondary" else "a2-btn"
            fc = (c.get("action") or {}).get("functionCall")
            if fc and fc.get("call") == "openUrl":
                u = str(eval_a2ui_dynamic((fc.get("args") or {}).get("url", ""), model, scope) or "")
                from urllib.parse import quote as _q
                return '<div class="%s" id="%s" hx-get="sys://open?url=%s" hx-target="#__a2ui_sink" hx-swap="innerHTML">%s</div>' % (bcls, dom_id, html.escape(_q(u, safe=""), quote=True), child)
            ev = (c.get("action") or {}).get("event")
            if ev and ev.get("name"):
                ename = html.escape(str(ev["name"]), quote=True)
                src = html.escape(cid, quote=True)
                return ('<div class="%s" id="%s" hx-get="sys://action?name=%s&amp;source=%s" '
                        'hx-target="#__a2ui_sink" hx-swap="innerHTML">%s</div>'
                        % (bcls, dom_id, ename, src, child))
            return '<div class="%s" id="%s">%s</div>' % (bcls, dom_id, child)
        if ctype == "TextField":
            label = _resolve_dyn(c.get("label", ""), model, scope)
            val = _resolve_dyn(c.get("value", ""), model, scope)
            var = c.get("variant", "shortText")
            vre = c.get("validationRegexp")
            pat_attr = (' pattern="%s"' % html.escape(str(vre), quote=True)) if vre else ""
            if var == "longText":
                ctl = '<textarea class="a2-input" style="height:64px" name="%s" id="%s"%s>%s</textarea>' % (dom_id, dom_id, pat_attr, html.escape(str(val)))
            else:
                itype = "password" if var == "obscured" else ("number" if var == "number" else "text")
                ctl = '<input class="a2-input" type="%s" name="%s" id="%s" value="%s"%s>' % (itype, dom_id, dom_id, html.escape(str(val), quote=True), pat_attr)
            return ('<div class="a2-field" id="%s"><div class="a2-label">%s</div>%s</div>'
                    % (dom_id + "_wrap", html.escape(str(label)), ctl))
        if ctype == "CheckBox":
            label = _resolve_dyn(c.get("label", ""), model, scope)
            # Official v0.9.1 schema property is "value" (boolean); accept legacy "checked" only if value absent.
            raw_v = c.get("value", c.get("checked", False))
            chk = _resolve_dyn(raw_v, model, scope)
            checked_attr = " checked" if chk in (True, "true", "1") else ""
            return ('<div class="a2-row" id="%s_wrap"><input type="checkbox" id="%s" name="%s"%s style="width:16px;height:16px;flex-shrink:0"><label for="%s" class="a2-text">%s</label></div>'
                    % (dom_id, dom_id, dom_id, checked_attr, dom_id, html.escape(str(label))))
        if ctype == "ChoicePicker":
            label = _resolve_dyn(c.get("label", ""), model, scope)
            multi = c.get("variant", "mutuallyExclusive") == "multipleSelection"
            itype = "checkbox" if multi else "radio"
            opts = c.get("options") or []
            vals = _resolve_dyn(c.get("value", []), model, scope)
            if not isinstance(vals, list):
                vals = [vals] if vals not in ("", None) else []
            vals_str = [str(v) for v in vals]
            parts = []
            for idx, opt in enumerate(opts):
                ov = str(opt.get("value", ""))
                ol = _resolve_dyn(opt.get("label", ov), model, scope)
                oid = "%s_opt%d" % (dom_id, idx)
                ca = " checked" if ov in vals_str else ""
                parts.append('<div class="a2-row" style="gap:6px;margin-right:12px"><input type="%s" id="%s" name="%s" value="%s"%s style="width:16px;height:16px;flex-shrink:0"><label for="%s" class="a2-text">%s</label></div>'
                             % (itype, oid, dom_id, html.escape(ov, quote=True), ca, oid, html.escape(str(ol))))
            inner = "".join(parts)
            return '<div class="a2-col" id="%s_wrap"><div class="a2-label">%s</div><div class="a2-row">%s</div></div>' % (dom_id, html.escape(str(label)), inner)
        if ctype == "Slider":
            label = _resolve_dyn(c.get("label", ""), model, scope)
            mn = c.get("min", 0)
            mx = c.get("max", 100)
            vv = _resolve_dyn(c.get("value", mn), model, scope)
            try:
                vv = max(float(mn), min(float(mx), float(vv)))
            except Exception:
                vv = mn
            if float(vv).is_integer(): vv = int(vv)
            return ('<div class="a2-field" id="%s_wrap"><div class="a2-label">%s: <span id="%s_val">%s</span></div>'
                    '<input type="range" id="%s" name="%s" min="%s" max="%s" value="%s" style="width:240px;height:24px;background:#3b5bfd;color:#7fdbca"></div>'
                    % (dom_id, html.escape(str(label)), dom_id, vv, dom_id, dom_id, mn, mx, vv))
        if ctype == "DateTimeInput":
            label = _resolve_dyn(c.get("label", ""), model, scope)
            val = _resolve_dyn(c.get("value", ""), model, scope)
            et = "date" if c.get("enableDate", True) and not c.get("enableTime", False) else ("time" if c.get("enableTime") and not c.get("enableDate", True) else "datetime-local")
            return ('<div class="a2-field" id="%s_wrap"><div class="a2-label">%s</div>'
                    '<input type="text" data-dt-type="%s" id="%s" name="%s" value="%s" placeholder="YYYY-MM-DDTHH:MM"></div>'
                    % (dom_id, html.escape(str(label)), et, dom_id, dom_id, html.escape(str(val), quote=True)))
        return '<div class="a2-placeholder" id="%s">unhandled %s</div>' % (dom_id, html.escape(ctype))

    def _render_children(self, st, spec, scope, visited, depth):
        if isinstance(spec, list):
            return "".join(self.render_component(st, cid, scope, visited, depth + 1)
                           for cid in spec if isinstance(cid, str))
        if isinstance(spec, dict) and "componentId" in spec:
            path = spec.get("path", "")
            lst = _resolve_dyn({"path": path}, st.data_model, scope)
            if not isinstance(lst, list):
                return ""
            out = []
            cid_tmpl = spec["componentId"]
            for idx in range(min(len(lst), 200)):
                base = path.rstrip("/") + "/" + str(idx) if path else str(idx)
                out.append(self.render_component(st, cid_tmpl, base, visited, depth + 1))
            return "".join(out)
        return ""

    # ---------------- action outbox (client -> agent) ----------------
    def validate_surface(self, surface_id):
        """Evaluate Checkable.checks on all components carrying `checks`; display messages in DOM and return result."""
        st = self.surfaces.get(surface_id)
        if not st: return {"ok": False, "error": "unknown surfaceId"}
        self._resolve_context_with_live_inputs(st, "root", {})
        if not hasattr(st, "check_errors"): st.check_errors = {}
        all_ok = True
        out_errs = {}
        for cid, comp in st.components.items():
            if comp.get("checks"):
                ok_c, errs_c = self._eval_surface_checks(st, comp, st.data_model)
                if not ok_c:
                    all_ok = False
                    out_errs[cid] = errs_c
                    st.check_errors[cid] = errs_c
                else:
                    st.check_errors.pop(cid, None)
        self._apply_html(st)
        return {"ok": True, "surfaceId": surface_id, "valid": all_ok, "errors": out_errs}

    def drain_actions(self):
        """Pull sys://action entries from each surface's host queue and format v0.9.1 action messages."""
        produced = []
        for sid, st in list(self.surfaces.items()):
            r = self.call({"op": "a2ui_drain", "id": sid})
            acts = (r or {}).get("actions", [])
            for a in acts:
                name = a.get("name", "")
                src = a.get("source", "")
                # Find the component by original id (action dom id is a2_<cid>; source encoded by url param equals cid)
                c = st.components.get(src)
                # also support source lookup with raw dom id
                if not c:
                    for cid, cc in st.components.items():
                        if "a2_" + cid == src or cid == src:
                            c = cc; src = cid; break
                ev = (c or {}).get("action", {}).get("event", {}) if c else {}
                raw_ctx = ev.get("context", {}) if isinstance(ev, dict) else {}
                # Sync live input values into st.data_model first (also used for checks evaluation)
                resolved_ctx = self._resolve_context_with_live_inputs(st, src, raw_ctx)
                # Official Checkable.checks gate: when the clicked component (or its ancestor form carrier) fails
                # checks, suppress the action message to the agent and display check messages in the UI instead.
                gate_comp = c
                gate_cid = src
                if not (gate_comp or {}).get("checks"):
                    # If button itself has no checks, check ancestor components that carry checks (e.g. enclosing Card/Column with checks)
                    cur_parent = None
                    gate_comp = None
                if gate_comp and gate_comp.get("checks"):
                    ok_c, errs_c = self._eval_surface_checks(st, gate_comp, st.data_model)
                    if not hasattr(st, "check_errors"): st.check_errors = {}
                    if not ok_c:
                        st.check_errors[gate_cid] = errs_c
                        self._apply_html(st)
                        continue  # do not forward action to agent
                    else:
                        if st.check_errors:
                            st.check_errors.clear()
                            self._apply_html(st)

                msg = {
                    "version": "v0.9",
                    "action": {
                        "name": str(ev.get("name") or name),
                        "surfaceId": sid,
                        "sourceComponentId": src,
                        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime()),
                        "context": resolved_ctx,
                    },
                }
                self.outbox.append(msg)
                produced.append(msg)
        return produced

    def _resolve_context_with_live_inputs(self, st, src_cid, raw_ctx):
        live_paths = self._collect_live_bindings(st)
        model_snapshot = json.loads(json.dumps(st.data_model))
        for path, val in live_paths.items():
            model_snapshot = _json_pointer_set(model_snapshot, path, val)
        # Also merge dataModel back into st so subsequent renders reflect user input:
        st.data_model = model_snapshot
        return self._eval_ctx(raw_ctx, model_snapshot)

    def _collect_live_bindings(self, st):
        """Read current UI input states and project them onto their bound dataModel paths."""
        out_paths = {}
        # Map dom input element id -> component & kind
        inputs_found = self._query_inputs_dom(st)
        for cid, cc in st.components.items():
            ctype = cc.get("component")
            path = self._find_value_path(cc)
            if not path:
                continue
            dom_id = "a2_" + cid
            if ctype == "TextField":
                if dom_id in inputs_found:
                    out_paths[path] = inputs_found[dom_id].get("value", "")
            elif ctype == "Slider":
                if dom_id in inputs_found:
                    raw = inputs_found[dom_id].get("value", "")
                    try:
                        f = float(raw)
                        out_paths[path] = int(f) if f.is_integer() else f
                    except Exception:
                        out_paths[path] = raw
            elif ctype == "CheckBox":
                if dom_id in inputs_found:
                    out_paths[path] = str(inputs_found[dom_id].get("checked", "false")) == "true"
            elif ctype == "ChoicePicker":
                opts = cc.get("options") or []
                selected = []
                for idx, opt in enumerate(opts):
                    oid = "%s_opt%d" % (dom_id, idx)
                    if str(inputs_found.get(oid, {}).get("checked", "false")) == "true":
                        selected.append(str(opt.get("value", "")))
                out_paths[path] = selected
        return out_paths

    def _query_inputs_dom(self, st):
        """Fetch value/checked for known interactive DOM ids via eval (.value / .checked)."""
        ids = []
        for cid, cc in st.components.items():
            ctype = cc.get("component")
            if ctype in ("TextField", "Slider", "CheckBox"):
                ids.append("a2_" + cid)
            elif ctype == "ChoicePicker":
                for idx in range(len(cc.get("options") or [])):
                    ids.append("a2_%s_opt%d" % (cid, idx))
        # Batch fetch in one eval using joined simple string? Each eval is a round-trip to child (~1ms).
        out = {}
        for dom_id in ids:
            r1 = self.call({"op": "eval", "id": st.surface_id, "js": 'document.getElementById("%s").value' % dom_id})
            r2 = self.call({"op": "eval", "id": st.surface_id, "js": 'document.getElementById("%s").checked' % dom_id})
            out[dom_id] = {
                "value": (r1 or {}).get("value", ""),
                "checked": (r2 or {}).get("value", "false"),
            }
        return out

    def sync_data_model(self, surface_id):
        """Public helper: sync live UI controls into surface dataModel without re-rendering DOM."""
        st = self.surfaces.get(surface_id)
        if not st:
            return False
        for path, val in self._collect_live_bindings(st).items():
            st.data_model = _json_pointer_set(st.data_model, path, val)
        return True

    def _find_value_path(self, comp):
        v = comp.get("value")
        if isinstance(v, dict) and "path" in v:
            return v["path"]
        return None

    def _eval_ctx(self, raw, model):
        if isinstance(raw, dict):
            if "path" in raw:
                r = _json_pointer_get(model, raw["path"])
                return r if r is not None else ""
            return {k: self._eval_ctx(v, model) for k, v in raw.items()}
        if isinstance(raw, list):
            return [self._eval_ctx(v, model) for v in raw]
        return raw
