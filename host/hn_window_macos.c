/*
 * hn_window_macos.c — M1 macOS real-window backend (plain C + ObjC runtime).
 *
 * No .m / no Objective-C compiler mode: AppKit objects are driven through
 * objc_msgSend and runtime-created subclasses (class_addMethod), linked
 * against -framework Cocoa -framework QuartzCore -framework CoreGraphics.
 * Styled after platform/hnp_macos.c, trimmed to the hn:os ABI v0.2 surface.
 *
 * Threading model: everything runs on the main thread from inside wasm host
 * callbacks. We never call [NSApp run]; `hn_window_pump` pulls events with
 * nextEventMatchingMask:untilDate:inMode:dequeue: and dispatches them with
 * sendEvent:. View callbacks capture input into `hn_event_t` and hand it to
 * the host queue; the host merges scripted events and turns close requests
 * into event.next() == -1.
 *
 * Input capture lives in the view (mouseMoved/mouseDragged/mouseDown/...,
 * keyDown/keyUp, scrollWheel, flagsChanged) so that window dragging can be
 * implemented in-view (mouseDown + mouseDragged + mouseUp); relying on
 * NSWindow's built-in movableByWindowBackground tracking risks swallowing
 * mouseUp/mouseDragged. `setMovableByWindowBackground:` is still set for the
 * draggable flag, with mouseDownCanMoveWindow: returning NO so AppKit leaves
 * the drag to us.
 *
 * Framebuffer: `hn_window_present` receives RGBA8 non-premultiplied, converts
 * to BGRA8 premultiplied (kCGImageAlphaPremultipliedFirst|32Little) and draws
 * the CGImage into an unflipped NSView (no CTM flip; probe-verified upright).
 * Retina: the 1x content frame is scaled by CoreGraphics into the backing
 * store (M1 has no HiDPI rendering path; see host/README.md).
 */
#include "hn_window.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <objc/message.h>
#include <objc/runtime.h>

#include <CoreGraphics/CoreGraphics.h>

/* ---------------- Objective-C runtime shims ---------------- */

static id hn_cls(const char *name) { return (id)objc_getClass(name); }
static SEL hn_sel(const char *name) { return sel_registerName(name); }

#define MSG0(ret, o, n) ((ret(*)(id, SEL))objc_msgSend)((id)(o), hn_sel(n))
#define MSG1(ret, o, n, a1) \
  ((ret(*)(id, SEL, id))objc_msgSend)((id)(o), hn_sel(n), (id)(a1))
#define MSGI(ret, o, n, i) \
  ((ret(*)(id, SEL, long))objc_msgSend)((id)(o), hn_sel(n), (long)(i))
#define MSGU(ret, o, n, u) \
  ((ret(*)(id, SEL, unsigned long))objc_msgSend)((id)(o), hn_sel(n), \
                                                 (unsigned long)(u))
#define MSGD(ret, o, n, d) \
  ((ret(*)(id, SEL, double))objc_msgSend)((id)(o), hn_sel(n), (double)(d))

static id hn_nsstr(const char *s) {
  return ((id(*)(id, SEL, const char *))objc_msgSend)(
      hn_cls("NSString"), hn_sel("stringWithUTF8String:"), s ? s : "");
}

static id hn_pool_push(void) {
  id pool_cls = hn_cls("NSAutoreleasePool");
  id o = pool_cls ? MSG0(id, pool_cls, "alloc") : NULL;
  return o ? MSG0(id, o, "init") : NULL;
}
static void hn_pool_pop(id pool) {
  if (pool) MSG0(void, pool, "drain");
}

/* NSEvent types (NSEvent.h; same values used by platform/hnp_macos.c). */
#define EV_LDOWN 1
#define EV_LUP 2
#define EV_RDOWN 3
#define EV_RUP 4
#define EV_MOVE 5
#define EV_LDRAG 6
#define EV_RDRAG 7
#define EV_OTHERDOWN 25
#define EV_OTHERUP 26
#define EV_OTHERDRAG 27
#define EV_KEYDOWN 10
#define EV_KEYUP 11
#define EV_FLAGS 12
#define EV_SCROLL 22

/* NSEventModifierFlags (NSEvent.h:169-172). */
#define NS_MOD_SHIFT (1UL << 17)
#define NS_MOD_CTRL (1UL << 18)
#define NS_MOD_ALT (1UL << 19)
#define NS_MOD_META (1UL << 20)

/* NSWindow levels: NSFloatingWindowLevel = kCGFloatingWindowLevel = 3. */
#define HN_NS_FLOATING_LEVEL 3L

/* mac virtual key codes (Events.h); values match mac_keycode_to_hnp. */
#define KVK_ANSI_Q 12
#define KVK_ANSI_W 13
#define KVK_ESCAPE 53

/* ---------------- global single-window state ---------------- */

static struct {
  id app;
  id win;
  id view;
  id delegate;
  id input_ctx;
  int32_t w, h;
  int32_t flags;
  int open;
  int dragging;
  CGPoint drag_start_mouse;
  CGRect drag_start_frame;
  int32_t cursor;
  int close_requested;

  hn_window_event_fn on_event;
  hn_window_close_fn on_close;
  void *ud;

  uint8_t *premul; /* BGRA8 premultiplied, CGImage data source */
  size_t premul_cap;
  CGImageRef cg;
  CGColorSpaceRef cs;

  uint64_t events_emitted;
  int key_active; /* window is key (focus in) */
} g;

static void hn_request_close(const char *why);

/* ---------------- App / class registration ---------------- */

static int hn_ensure_app(void) {
  if (g.app) return 0;
  g.app = MSG0(id, hn_cls("NSApplication"), "sharedApplication");
  if (!g.app) return -1;
  MSG0(void, g.app, "finishLaunching");
  MSGI(void, g.app, "setActivationPolicy:", 1); /* accessory: no Dock icon */
  return 0;
}

/* emit helper (defined below; forward decl for view/delegate callbacks) */
static void hn_emit(int32_t kind, double x, double y, double dx, double dy,
                    int32_t key, int32_t mods, const uint8_t *text,
                    size_t text_len);

static void hn_apply_cursor(void);

/* Coordinate conversion: NSEvent locationInWindow -> content CSS px
 * (top-left origin, y down). The view is unflipped; its frame origin in
 * window coordinates is subtracted first (titled windows shift it). */
static int hn_event_point(id ev, double *ox, double *oy) {
  if (!g.view || g.w < 1 || g.h < 1) return 0;
  CGPoint p = MSG0(CGPoint, ev, "locationInWindow");
  CGRect vf = MSG0(CGRect, g.view, "frame");
  *ox = (double)p.x - (double)vf.origin.x;
  *oy = (double)g.h - ((double)p.y - (double)vf.origin.y);
  return 1;
}

static int32_t hn_mods_from_event(id ev) {
  unsigned long f = MSG0(unsigned long, ev, "modifierFlags");
  int32_t m = 0;
  if (f & NS_MOD_SHIFT) m |= HN_MOD_SHIFT;
  if (f & NS_MOD_CTRL) m |= HN_MOD_CTRL;
  if (f & NS_MOD_ALT) m |= HN_MOD_ALT;
  if (f & NS_MOD_META) m |= HN_MOD_META;
  return m;
}

/* mac virtual key code -> hnp_key (same table as platform/hnp_macos.c). */
static int32_t hn_key_from_native(unsigned short kc) {
  switch (kc) {
  case 53: return HNP_KEY_ESCAPE;
  case 36: return HNP_KEY_RETURN;
  case 76: return HNP_KEY_ENTER_NUMPAD;
  case 48: return HNP_KEY_TAB;
  case 51: return HNP_KEY_BACKSPACE;
  case 117: return HNP_KEY_DELETE;
  case 123: return HNP_KEY_LEFT;
  case 124: return HNP_KEY_RIGHT;
  case 125: return HNP_KEY_DOWN;
  case 126: return HNP_KEY_UP;
  case 115: return HNP_KEY_HOME;
  case 119: return HNP_KEY_END;
  case 116: return HNP_KEY_PAGE_UP;
  case 121: return HNP_KEY_PAGE_DOWN;
  case 114: return HNP_KEY_INSERT;
  case 71: return HNP_KEY_SCROLL_LOCK;
  case 57: return HNP_KEY_CAPS_LOCK;
  case 122: return HNP_KEY_F1;
  case 120: return HNP_KEY_F2;
  case 99: return HNP_KEY_F3;
  case 118: return HNP_KEY_F4;
  case 96: return HNP_KEY_F5;
  case 97: return HNP_KEY_F6;
  case 98: return HNP_KEY_F7;
  case 100: return HNP_KEY_F8;
  case 101: return HNP_KEY_F9;
  case 109: return HNP_KEY_F10;
  case 103: return HNP_KEY_F11;
  case 111: return HNP_KEY_F12;
  case 49: return HNP_KEY_SPACE;
  default: return HNP_KEY_PRINTABLE;
  }
}

/* UTF-8 text carried by a key-down event (printable keys / space only). */
static size_t hn_key_text(id ev, int32_t key, int32_t mods, uint8_t *out,
                          size_t cap) {
  if (key == HNP_KEY_SPACE) {
    if (cap > 0) out[0] = ' ';
    return cap > 0 ? 1 : 0;
  }
  if (key != HNP_KEY_PRINTABLE) return 0;
  if (mods & (HN_MOD_CTRL | HN_MOD_META)) return 0; /* shortcuts: no text */
  id ch = MSG0(id, ev, "characters");
  if (!ch) return 0;
  const char *s =
      ((const char *(*)(id, SEL))objc_msgSend)((id)ch, hn_sel("UTF8String"));
  if (!s || !s[0]) return 0;
  if ((unsigned char)s[0] < 0x20 || (unsigned char)s[0] == 0x7f) return 0;
  size_t n = strlen(s);
  if (n > cap) n = cap;
  memcpy(out, s, n);
  return n;
}

/* ---------------- view callbacks (input capture) ---------------- */

static void hn_view_draw_rect(id self, SEL cmd, CGRect dirty) {
  (void)self;
  (void)cmd;
  (void)dirty;
  if (!g.cg || g.w < 1 || g.h < 1) return;
  id nctx = MSG0(id, hn_cls("NSGraphicsContext"), "currentContext");
  if (!nctx) return;
  CGContextRef cg =
      (CGContextRef)((void *(*)(id, SEL))objc_msgSend)(nctx, hn_sel("CGContext"));
  if (!cg) return;
  /* No CTM flip: in an unflipped NSView's drawRect: context the CGImage's
   * first row lands at the top of the rect (verified by pixel probe). */
  CGContextDrawImage(cg, CGRectMake(0, 0, (double)g.w, (double)g.h), g.cg);
}

static signed char hn_view_accepts_first_responder(id self, SEL cmd) {
  (void)self;
  (void)cmd;
  return 1;
}
static signed char hn_view_accepts_first_mouse(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  (void)ev;
  return 1;
}
/* Drag is implemented in mouseDragged:, not by AppKit's window-background
 * tracking (which can swallow mouseUp / drag events). Returning NO keeps
 * AppKit out of the way; setMovableByWindowBackground: is still set for the
 * draggable flag as declared. */
static signed char hn_view_mouse_down_can_move(id self, SEL cmd) {
  (void)self;
  (void)cmd;
  return 0;
}

static void hn_drag_begin(void) {
  if (!g.win || !(g.flags & HN_WIN_FLAG_DRAGGABLE)) return;
  g.dragging = 1;
  g.drag_start_mouse = MSG0(CGPoint, hn_cls("NSEvent"), "mouseLocation");
  g.drag_start_frame = MSG0(CGRect, g.win, "frame");
}

static void hn_drag_update(void) {
  if (!g.dragging || !g.win) return;
  CGPoint m = MSG0(CGPoint, hn_cls("NSEvent"), "mouseLocation");
  CGRect f = g.drag_start_frame;
  f.origin.x = g.drag_start_frame.origin.x + (m.x - g.drag_start_mouse.x);
  f.origin.y = g.drag_start_frame.origin.y + (m.y - g.drag_start_mouse.y);
  ((void (*)(id, SEL, CGRect, int))objc_msgSend)(
      g.win, hn_sel("setFrame:display:"), f, 1);
}

static void hn_view_mouse_moved(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (!hn_event_point(ev, &x, &y)) return;
  hn_apply_cursor();
  hn_emit(HN_EV_MOVE, x, y, 0, 0, 0, hn_mods_from_event(ev), NULL, 0);
}

static void hn_view_mouse_dragged(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_MOVE, x, y, 0, 0, 0, hn_mods_from_event(ev), NULL, 0);
  hn_drag_update();
}

static void hn_view_mouse_down(id self, SEL cmd, id ev) {
  if (g.win) MSG1(void, g.win, "makeFirstResponder:", self);
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_DOWN, x, y, 0, 0, 0, hn_mods_from_event(ev), NULL, 0);
  hn_drag_begin();
}

static void hn_view_mouse_up(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_UP, x, y, 0, 0, 0, hn_mods_from_event(ev), NULL, 0);
  g.dragging = 0;
}

static void hn_view_right_mouse_down(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_DOWN, x, y, 0, 0, 2, hn_mods_from_event(ev), NULL, 0);
}
static void hn_view_right_mouse_up(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_UP, x, y, 0, 0, 2, hn_mods_from_event(ev), NULL, 0);
}
static void hn_view_other_mouse_down(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_DOWN, x, y, 0, 0, 1, hn_mods_from_event(ev), NULL, 0);
}
static void hn_view_other_mouse_up(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_UP, x, y, 0, 0, 1, hn_mods_from_event(ev), NULL, 0);
}
static void hn_view_right_mouse_dragged(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_MOVE, x, y, 0, 0, 0, hn_mods_from_event(ev), NULL, 0);
}
static void hn_view_other_mouse_dragged(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (hn_event_point(ev, &x, &y))
    hn_emit(HN_EV_MOVE, x, y, 0, 0, 0, hn_mods_from_event(ev), NULL, 0);
}

static void hn_view_scroll_wheel(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  double x, y;
  if (!hn_event_point(ev, &x, &y)) return;
  double dx = MSG0(double, ev, "scrollingDeltaX");
  double dy = MSG0(double, ev, "scrollingDeltaY");
  signed char precise = MSG0(signed char, ev, "hasPreciseScrollingDeltas");
  if (!precise) { /* line-based wheel -> pixels */
    dx *= 16.0;
    dy *= 16.0;
  }
  /* Cocoa: positive scrollingDelta = scroll up/left (page up/left); the ABI
   * wants positive dy = down and positive dx = right (browser wheel sign). */
  hn_emit(HN_EV_SCROLL, x, y, -dx, -dy, 0, hn_mods_from_event(ev), NULL, 0);
}

/* ---- NSTextInputClient (IME composition via interpretKeyEvents) ---- */
#define HN_EV_IME 12
#define NS_RANGE_NOT_FOUND (~(HN_NSUInt)0)
typedef unsigned long HN_NSUInt;
typedef struct { HN_NSUInt location; HN_NSUInt length; } HN_NSRange;

typedef CGRect NSRect;
static bool g_has_marked = false;
static int32_t g_caret_x = -1, g_caret_y = -1, g_caret_w = 0, g_caret_h = 20;
static bool g_ime_inserted_or_marked = false;

static id hn_obj_str(id obj) {
  if (!obj) return NULL;
  const char *cls_name = class_getName(object_getClass(obj));
  if (cls_name && strstr(cls_name, "NSString")) return obj;
  /* NSAttributedString -> string */
  if (class_getInstanceMethod(object_getClass(obj), sel_registerName("string")) != NULL) {
    return MSG0(id, obj, "string");
  }
  return NULL;
}

static void hn_emit_ime_text(int mode, id text_obj) {
  id s = hn_obj_str(text_obj);
  const char *u8 = s ? ((const char *(*)(id, SEL))objc_msgSend)(s, sel_registerName("UTF8String")) : NULL;
  size_t len = u8 ? strlen(u8) : 0;
  uint8_t buf[HN_EVENT_TEXT_MAX];
  if (len > HN_EVENT_TEXT_MAX) len = HN_EVENT_TEXT_MAX;
  if (len > 0) memcpy(buf, u8, len);
  hn_emit(HN_EV_IME, 0, 0, 0, 0, mode, 0, len ? buf : NULL, len);
}

static id hn_view_input_context(id self) {
  (void)self;
  if (!g.input_ctx) {
    Class cls = objc_getClass("NSTextInputContext");
    if (cls) {
      id obj = MSG0(id, cls, "alloc");
      g.input_ctx = MSG1(id, obj, "initWithClient:", g.view);
    }
  }
  return g.input_ctx;
}

static void hn_view_insert_text(id self, SEL cmd, id string, HN_NSRange replacement_range) {
  (void)self; (void)cmd; (void)replacement_range;
  g_ime_inserted_or_marked = true;
  g_has_marked = false;
  hn_emit_ime_text(1, string); /* key=1 -> insertText commit */
}

static void hn_view_set_marked_text(id self, SEL cmd, id string, HN_NSRange selected_range, HN_NSRange replacement_range) {
  (void)self; (void)cmd; (void)selected_range; (void)replacement_range;
  g_ime_inserted_or_marked = true;
  id s = hn_obj_str(string);
  unsigned long len = s ? MSG0(unsigned long, s, "length") : 0;
  if (len == 0) {
    g_has_marked = false;
    hn_emit_ime_text(2, NULL); /* empty marked text -> end composition */
  } else {
    g_has_marked = true;
    hn_emit_ime_text(0, string);
  }
}

static void hn_view_unmark_text(id self, SEL cmd) {
  (void)self; (void)cmd;
  g_ime_inserted_or_marked = true;
  if (g_has_marked) {
    g_has_marked = false;
    hn_emit_ime_text(2, NULL); /* key=2 -> unmarkText */
  }
}

static bool hn_view_has_marked_text(id self, SEL cmd) {
  (void)self; (void)cmd;
  return g_has_marked;
}

static HN_NSRange hn_view_marked_range(id self, SEL cmd) {
  (void)self; (void)cmd;
  if (g_has_marked) {
    HN_NSRange r = {0, 0};
    return r;
  }
  HN_NSRange r = {NS_RANGE_NOT_FOUND, 0};
  return r;
}

static HN_NSRange hn_view_selected_range(id self, SEL cmd) {
  (void)self; (void)cmd;
  HN_NSRange r = {0, 0};
  return r;
}

static id hn_view_attributed_substring(id self, SEL cmd, HN_NSRange range, HN_NSRange *actual) {
  (void)self; (void)cmd; (void)range;
  if (actual) { actual->location = NS_RANGE_NOT_FOUND; actual->length = 0; }
  return NULL;
}

static id hn_view_valid_attributes_for_marked_text(id self, SEL cmd) {
  (void)self;
  (void)cmd;
  /* NSTextInputClient @required: attribute keys accepted for marked (composed)
   * text. We only support plain text composition, so return an empty array. */
  return MSG0(id, hn_cls("NSArray"), "array");
}

static unsigned long hn_view_character_index(id self, SEL cmd, CGPoint point) {
  (void)self; (void)cmd; (void)point;
  return 0;
}

static CGRect hn_view_first_rect(id self, SEL cmd, HN_NSRange range, HN_NSRange *actual) {
  (void)self; (void)cmd; (void)range;
  if (actual) { actual->location = 0; actual->length = 0; }
  if (!g.win || !g.view) { CGRect z = { {0, 0}, {0, 0} }; return z; }
  CGFloat vx = 80.0, vy = 40.0, vw = 4.0, vh = 22.0;
  if (g_caret_x >= 0) {
    vx = (CGFloat)g_caret_x;
    /* Content CSS px has y down from top; unflipped NSView has y up from bottom. */
    vy = (CGFloat)g.h - (CGFloat)g_caret_y - (CGFloat)g_caret_h;
    vw = (CGFloat)(g_caret_w > 0 ? g_caret_w : 4);
    vh = (CGFloat)(g_caret_h > 0 ? g_caret_h : 20);
  }
  NSRect local = { { vx, vy }, { vw, vh } };
  NSRect screen = ((NSRect(*)(id, SEL, NSRect))objc_msgSend)(g.win, sel_registerName("convertRectToScreen:"), local);
  CGRect out = { { screen.origin.x, screen.origin.y }, { screen.size.width, screen.size.height } };
  return out;
}

static void hn_view_do_command_by_selector(id self, SEL cmd, SEL selector) {
  (void)self; (void)cmd;
  /* Basic editing commands during composition: handled via doCommandBySelector or interpreted as keys.
   * Forward common selector names to key codes for commit/backspace/cancel. */
  const char *n = sel_getName(selector);
  if (n && (strcmp(n, "deleteBackward:") == 0 || strcmp(n, "moveLeft:") == 0 ||
            strcmp(n, "moveRight:") == 0 || strcmp(n, "insertNewline:") == 0)) {
    int32_t kc = 4;
      if (strcmp(n, "moveLeft:") == 0) kc = 6;
      else if (strcmp(n, "moveRight:") == 0) kc = 7;
      else if (strcmp(n, "insertNewline:") == 0) kc = 2;
      hn_emit(HN_EV_KEY_DOWN, 0, 0, 0, 0, kc, 0, NULL, 0);
  }
}

static void hn_view_key_down(id self, SEL cmd, id ev) {
  (void)cmd;
  unsigned short kc = MSG0(unsigned short, ev, "keyCode");
  int32_t mods = hn_mods_from_event(ev);
  int meta = (mods & HN_MOD_META) != 0;
  if (kc == KVK_ESCAPE && !g_has_marked) {
    hn_request_close("esc");
    return;
  } else if (meta && kc == KVK_ANSI_W) {
    hn_request_close("cmd-w");
    return;
  } else if (meta && kc == KVK_ANSI_Q) {
    hn_request_close("cmd-q");
    return;
  }
  /* Route through IME (NSTextInputClient). Only swallow keyDown if IME consumed it
   * (started/updated composition or inserted text) or it is a plain printable key without Ctrl/Meta. */
  g_ime_inserted_or_marked = false;
  Class arr_cls = objc_getClass("NSArray");
  id arr = ((id(*)(id, SEL, id))objc_msgSend)((id)arr_cls, sel_registerName("arrayWithObject:"), ev);
  MSG1(void, self, "interpretKeyEvents:", arr);
  if (g_ime_inserted_or_marked || g_has_marked) {
    return;
  }
  /* Fallback: non-text navigation / shortcut keys. */
  int32_t key = hn_key_from_native(kc);
  uint8_t text[HN_EVENT_TEXT_MAX];
  size_t tlen = hn_key_text(ev, key, mods, text, sizeof(text));
  if (mods & (HN_MOD_CTRL | HN_MOD_META) || tlen == 0 || kc == KVK_ESCAPE) {
    hn_emit(HN_EV_KEY_DOWN, 0, 0, 0, 0, key, mods, NULL, 0);
  } else {
    /* Printable ASCII key already handled by insertText normally; emit as KEY_DOWN only if insertText didn't fire. */
    hn_emit(HN_EV_KEY_DOWN, 0, 0, 0, 0, key, mods, text, tlen);
  }
}

static void hn_view_key_up(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  unsigned short kc = MSG0(unsigned short, ev, "keyCode");
  int32_t mods = hn_mods_from_event(ev);
  hn_emit(HN_EV_KEY_UP, 0, 0, 0, 0, hn_key_from_native(kc), mods, NULL, 0);
}

/* No modifier-only event kind in the ABI; track state and let each event
 * carry its own modifierFlags (already done above). */
static void hn_view_flags_changed(id self, SEL cmd, id ev) {
  (void)self;
  (void)cmd;
  (void)hn_mods_from_event(ev);
}

static Class hn_ensure_view_class(void) {
  Class c = (Class)objc_getClass("HnWindowView");
  if (c) return c;
  c = objc_allocateClassPair((Class)objc_getClass("NSView"), "HnWindowView", 0);
  if (!c) return NULL;
  class_addMethod(c, hn_sel("drawRect:"), (IMP)hn_view_draw_rect,
                  "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
  class_addMethod(c, hn_sel("acceptsFirstResponder"),
                  (IMP)hn_view_accepts_first_responder, "c@:");
  class_addMethod(c, hn_sel("acceptsFirstMouse:"),
                  (IMP)hn_view_accepts_first_mouse, "c@:@");
  class_addMethod(c, hn_sel("mouseDownCanMoveWindow"),
                  (IMP)hn_view_mouse_down_can_move, "c@:");
  class_addMethod(c, hn_sel("mouseMoved:"), (IMP)hn_view_mouse_moved, "v@:@");
  class_addMethod(c, hn_sel("mouseDragged:"), (IMP)hn_view_mouse_dragged,
                  "v@:@");
  class_addMethod(c, hn_sel("mouseDown:"), (IMP)hn_view_mouse_down, "v@:@");
  class_addMethod(c, hn_sel("mouseUp:"), (IMP)hn_view_mouse_up, "v@:@");
  class_addMethod(c, hn_sel("rightMouseDown:"), (IMP)hn_view_right_mouse_down,
                  "v@:@");
  class_addMethod(c, hn_sel("rightMouseUp:"), (IMP)hn_view_right_mouse_up,
                  "v@:@");
  class_addMethod(c, hn_sel("otherMouseDown:"), (IMP)hn_view_other_mouse_down,
                  "v@:@");
  class_addMethod(c, hn_sel("otherMouseUp:"), (IMP)hn_view_other_mouse_up,
                  "v@:@");
  class_addMethod(c, hn_sel("rightMouseDragged:"),
                  (IMP)hn_view_right_mouse_dragged, "v@:@");
  class_addMethod(c, hn_sel("otherMouseDragged:"),
                  (IMP)hn_view_other_mouse_dragged, "v@:@");
  class_addMethod(c, hn_sel("scrollWheel:"), (IMP)hn_view_scroll_wheel,
                  "v@:@");
  class_addMethod(c, hn_sel("keyDown:"), (IMP)hn_view_key_down, "v@:@");
  class_addMethod(c, hn_sel("keyUp:"), (IMP)hn_view_key_up, "v@:@");
  class_addMethod(c, hn_sel("flagsChanged:"), (IMP)hn_view_flags_changed,
                  "v@:@");
  /* NSTextInputClient protocol (basic non-dynamic subclass methods suffice on AppKit) */
  class_addMethod(c, hn_sel("inputContext"), (IMP)hn_view_input_context, "@:@");
  class_addMethod(c, hn_sel("insertText:replacementRange:"), (IMP)hn_view_insert_text, "v@:@{NSRange=QQ}");
  class_addMethod(c, hn_sel("setMarkedText:selectedRange:replacementRange:"), (IMP)hn_view_set_marked_text, "v@:@{NSRange=QQ}{NSRange=QQ}");
  class_addMethod(c, hn_sel("unmarkText"), (IMP)hn_view_unmark_text, "v@:");
  class_addMethod(c, hn_sel("hasMarkedText"), (IMP)hn_view_has_marked_text, "B@:");
  class_addMethod(c, hn_sel("markedRange"), (IMP)hn_view_marked_range, "{NSRange=QQ}@:");
  class_addMethod(c, hn_sel("selectedRange"), (IMP)hn_view_selected_range, "{NSRange=QQ}@:");
  class_addMethod(c, hn_sel("attributedSubstringForProposedRange:actualRange:"), (IMP)hn_view_attributed_substring, "@:@{NSRange=QQ}^{NSRange=QQ}");
  class_addMethod(c, hn_sel("validAttributesForMarkedText"), (IMP)hn_view_valid_attributes_for_marked_text, "@@:");
  class_addMethod(c, hn_sel("characterIndexForPoint:"), (IMP)hn_view_character_index, "Q@:{CGPoint=dd}");
  class_addMethod(c, hn_sel("firstRectForCharacterRange:actualRange:"), (IMP)hn_view_first_rect, "{CGRect={CGPoint=dd}{CGSize=dd}}@:{NSRange=QQ}^{NSRange=QQ}");
  class_addMethod(c, hn_sel("doCommandBySelector:"), (IMP)hn_view_do_command_by_selector, "v@::");
  objc_registerClassPair(c);
  return c;
}

/* ---------------- window delegate (close + focus) ---------------- */

static signed char hn_delegate_should_close(id self, SEL cmd, id sender) {
  (void)self;
  (void)cmd;
  (void)sender;
  /* Defer: the host turns the close request into event.next() == -1 and
   * closes the window after the guest exits (so queued events drain first). */
  hn_request_close("close-button");
  return 0;
}

static void hn_delegate_become_key(id self, SEL cmd, id note) {
  (void)self;
  (void)cmd;
  (void)note;
  if (g.key_active) return;
  g.key_active = 1;
  hn_emit(HN_EV_FOCUS_IN, 0, 0, 0, 0, 0, 0, NULL, 0);
}

static void hn_delegate_resign_key(id self, SEL cmd, id note) {
  (void)self;
  (void)cmd;
  (void)note;
  if (!g.key_active) return;
  g.key_active = 0;
  hn_emit(HN_EV_FOCUS_OUT, 0, 0, 0, 0, 0, 0, NULL, 0);
}

static id hn_ensure_delegate(void) {
  if (g.delegate) return g.delegate;
  Class c = (Class)objc_getClass("HnWindowDelegate");
  if (!c) {
    c = objc_allocateClassPair((Class)objc_getClass("NSObject"),
                               "HnWindowDelegate", 0);
    if (!c) return NULL;
    class_addMethod(c, hn_sel("windowShouldClose:"),
                    (IMP)hn_delegate_should_close, "c@:@");
    class_addMethod(c, hn_sel("windowDidBecomeKey:"),
                    (IMP)hn_delegate_become_key, "v@:@");
    class_addMethod(c, hn_sel("windowDidResignKey:"),
                    (IMP)hn_delegate_resign_key, "v@:@");
    objc_registerClassPair(c);
  }
  id d = MSG0(id, c, "alloc");
  d = d ? MSG0(id, d, "init") : NULL;
  g.delegate = d;
  return d;
}

/* ---------------- emit / close / cursor ---------------- */

static void hn_emit(int32_t kind, double x, double y, double dx, double dy,
                    int32_t key, int32_t mods, const uint8_t *text,
                    size_t text_len) {
  hn_event_t ev;
  memset(&ev, 0, sizeof(ev));
  ev.kind = kind;
  ev.x = (float)x;
  ev.y = (float)y;
  ev.dx = (float)dx;
  ev.dy = (float)dy;
  ev.key = key;
  ev.mods = mods;
  if (text && text_len > 0) {
    if (text_len > HN_EVENT_TEXT_MAX) text_len = HN_EVENT_TEXT_MAX;
    memcpy(ev.text, text, text_len);
    ev.text_len = (int32_t)text_len;
  }
  g.events_emitted++;
  if (g.on_event) g.on_event(g.ud, &ev);
}

static void hn_request_close(const char *why) {
  if (g.close_requested) return;
  g.close_requested = 1;
  fprintf(stderr, "[hn_window] close requested (%s)\n", why ? why : "?");
  fflush(stderr);
  if (g.on_close) g.on_close(g.ud);
}

static void hn_apply_cursor(void) {
  const char *name = g.cursor == 1   ? "pointingHandCursor"
                     : g.cursor == 2 ? "IBeamCursor"
                                     : "arrowCursor";
  id cur = MSG0(id, hn_cls("NSCursor"), name);
  if (cur) MSG0(void, cur, "set");
}

/* ---------------- public backend API ---------------- */

int hn_window_supported(void) { return 1; }

int hn_window_is_open(void) { return g.open && g.win != NULL; }

static double hn_primary_screen_height(void) {
  id arr = MSG0(id, hn_cls("NSScreen"), "screens");
  id s = arr ? ((id(*)(id, SEL, unsigned long))objc_msgSend)(
                   arr, hn_sel("objectAtIndex:"), 0UL)
             : NULL;
  if (!s) s = MSG0(id, hn_cls("NSScreen"), "mainScreen");
  if (!s) return 0;
  CGRect f = MSG0(CGRect, s, "frame");
  return (double)f.size.height;
}

static int64_t g_reveal_start_ms = -1;
static int g_reveal_duration_ms = 480;
static int g_dock_policy_val = 1;

static int64_t hn_now_ms_mono(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000LL + (int64_t)ts.tv_nsec / 1000000LL;
}

double hn_window_get_alpha(void) {
  if (!g.open || !g.win) return -1.0;
  return ((double (*)(id, SEL))objc_msgSend)(g.win, hn_sel("alphaValue"));
}

int hn_window_dock_policy(void) {
  return g_dock_policy_val;
}

int hn_window_open(const char *title, int32_t width, int32_t height,
                   int32_t flags, int32_t x, int32_t y,
                   hn_window_event_fn on_event, hn_window_close_fn on_close,
                   void *ud, int32_t *out_width, int32_t *out_height, char *err,
                   size_t err_cap) {
  if (err && err_cap) err[0] = 0;
  if (g.open || g.win) {
    if (err && err_cap) snprintf(err, err_cap, "window already open (single window)");
    return -2;
  }
  if (width <= 0 || height <= 0 || width > 8192 || height > 8192) {
    if (err && err_cap) snprintf(err, err_cap, "invalid window size %dx%d", width, height);
    return -2;
  }
  g.on_event = on_event;
  g.on_close = on_close;
  g.ud = ud;
  g.flags = flags;
  g.cursor = 0;
  g.close_requested = 0;
  g.key_active = 0;
  g.dragging = 0;
  g.events_emitted = 0;
  if (hn_ensure_app() != 0) {
    if (err && err_cap) snprintf(err, err_cap, "NSApplication unavailable");
    return -2;
  }
  id pool = hn_pool_push();
  Class vcls = hn_ensure_view_class();
  if (!vcls) {
    hn_pool_pop(pool);
    if (err && err_cap) snprintf(err, err_cap, "NSView subclass registration failed");
    return -2;
  }

  /* Titled windows get Titled|Closable|Miniaturizable; never Resizable (M1
   * fixed content size). Frameless => style 0 (content == window). */
  int is_panel = (flags & HN_WIN_FLAG_NONACTIVATING) != 0;
  unsigned long style =
      (flags & HN_WIN_FLAG_FRAMELESS) ? 0UL : (1UL | 2UL | 4UL);
  if (is_panel) style |= 128UL; /* NSWindowStyleMaskNonactivatingPanel (1 << 7) */
  CGRect content = {{0, 0}, {(double)width, (double)height}};
  id win = MSG0(id, hn_cls(is_panel ? "NSPanel" : "NSWindow"), "alloc");
  win = ((id(*)(id, SEL, CGRect, unsigned long, unsigned long, int))objc_msgSend)(
      win, hn_sel("initWithContentRect:styleMask:backing:defer:"), content,
      style, 2UL, 0);
  if (!win) {
    hn_pool_pop(pool);
    if (err && err_cap) snprintf(err, err_cap, "NSWindow creation failed");
    return -2;
  }
  MSGI(void, win, "setReleasedWhenClosed:", 0);
  MSG1(void, win, "setTitle:", hn_nsstr(title ? title : "hn"));
  if (flags & HN_WIN_FLAG_TRANSPARENT) {
    MSGI(void, win, "setOpaque:", 0);
    MSG1(void, win, "setBackgroundColor:",
         MSG0(id, hn_cls("NSColor"), "clearColor"));
  }
  if (is_panel) {
    MSGI(void, win, "setBecomesKeyOnlyIfNeeded:", 1);
    MSG1(void, win, "setFloatingPanel:", (id)1);
    fprintf(stderr, "[hn:os] window: created nonactivating NSPanel surface\n");
  }
  if (flags & HN_WIN_FLAG_ALWAYS_ON_TOP)
    MSGI(void, win, "setLevel:", HN_NS_FLOATING_LEVEL);
  if (flags & HN_WIN_FLAG_NO_SHADOW) MSGI(void, win, "setHasShadow:", 0);
  if (flags & HN_WIN_FLAG_CLICK_THROUGH)
    MSGI(void, win, "setIgnoresMouseEvents:", 1);
  if (flags & HN_WIN_FLAG_DRAGGABLE)
    MSGI(void, win, "setMovableByWindowBackground:", 1);
  MSGI(void, win, "setAcceptsMouseMovedEvents:", 1);

  id view = MSG0(id, vcls, "alloc");
  view = view ? ((id(*)(id, SEL, CGRect))objc_msgSend)(
                    view, hn_sel("initWithFrame:"), content)
              : NULL;
  if (!view) {
    MSG0(void, win, "release");
    hn_pool_pop(pool);
    if (err && err_cap) snprintf(err, err_cap, "NSView creation failed");
    return -2;
  }
  if (flags & HN_WIN_FLAG_GLASS) {
    /* Frosted glass background via NSVisualEffectView as contentView; engine HnView sits on top drawing alpha UI. */
    MSGI(void, win, "setOpaque:", 0);
    MSG1(void, win, "setBackgroundColor:", MSG0(id, hn_cls("NSColor"), "clearColor"));
    int mi = (flags >> 12) & 0xF;
    long mat = 6; /* NSVisualEffectMaterialPopover */
    if (mi == 1) mat = 7;        /* Sidebar */
    else if (mi == 2) mat = 13;  /* HUDWindow */
    else if (mi == 3) mat = 21;  /* UnderWindowBackground */
    Class veCls = (Class)hn_cls("NSVisualEffectView");
    id vev = MSG0(id, veCls, "alloc");
    CGRect cb = { {0, 0}, { (double)width, (double)height } };
    vev = ((id(*)(id, SEL, CGRect))objc_msgSend)(vev, hn_sel("initWithFrame:"), cb);
    if (vev) {
      ((void (*)(id, SEL, long))objc_msgSend)(vev, hn_sel("setMaterial:"), (long)mat);
      ((void (*)(id, SEL, long))objc_msgSend)(vev, hn_sel("setBlendingMode:"), 0L);
      ((void (*)(id, SEL, long))objc_msgSend)(vev, hn_sel("setState:"), 1L);
      /* Use dark vibrant appearance so light UI text stays legible on frosted glass. */
      id ap = MSG1(id, hn_cls("NSAppearance"), "appearanceNamed:", hn_nsstr("NSAppearanceNameDarkAqua"));
      if (ap) MSG1(void, vev, "setAppearance:", ap);
      MSGI(void, vev, "setWantsLayer:", 1);
      id layer = MSG0(id, vev, "layer");
      double radius = 18.0;
      const char *r_env = getenv("HN_GLASS_RADIUS");
      if (r_env && atof(r_env) > 0) radius = atof(r_env);
      if (layer) {
        ((void (*)(id, SEL, double))objc_msgSend)(layer, hn_sel("setCornerRadius:"), radius);
        MSGI(void, layer, "setMasksToBounds:", 1);
      }
      MSG1(void, win, "setContentView:", vev);
      MSG1(void, vev, "addSubview:", view);
      CGRect vb = ((CGRect (*)(id, SEL))objc_msgSend)(vev, hn_sel("bounds"));
      ((void (*)(id, SEL, CGRect))objc_msgSend)(view, hn_sel("setFrame:"), vb);
      fprintf(stderr, "[hn:os] window: glass surface enabled (NSVisualEffectView material=%ld, cornerRadius=%.1f)\n", (long)mat, radius);
    } else {
      MSG1(void, win, "setContentView:", view);
    }
  } else {
  MSG1(void, win, "setContentView:", view);
  }
  id del = hn_ensure_delegate();
  if (del) MSG1(void, win, "setDelegate:", del);

  if (x == HN_WIN_POS_AUTO || y == HN_WIN_POS_AUTO) {
    MSG0(void, win, "center");
  } else {
    CGRect fr = MSG0(CGRect, win, "frame");
    double ph = hn_primary_screen_height();
    CGPoint o = {(double)x, ph - (double)y - (double)fr.size.height};
    ((void (*)(id, SEL, CGPoint))objc_msgSend)(win, hn_sel("setFrameOrigin:"),
                                               o);
  }

  /* 无感窗口（nonactivating NSPanel / hn-glass）：若出现位置正好盖在鼠标指针上，
     先挪到指针下方（可见区不足则上方），避免窗口出现瞬间截获用户正要点的鼠标事件。
     这里统一用 Cocoa 全局坐标（左下原点）：NSEvent.mouseLocation 与 NSWindow.frame 同一坐标系。 */
  if (flags & HN_WIN_FLAG_NONACTIVATING) {
    CGPoint ml = MSG0(CGPoint, hn_cls("NSEvent"), "mouseLocation");
    CGRect fr = MSG0(CGRect, win, "frame");
    if (ml.x >= fr.origin.x && ml.x < fr.origin.x + fr.size.width &&
        ml.y >= fr.origin.y && ml.y < fr.origin.y + fr.size.height) {
      CGRect sf = { {0, 0}, {0, 0} };
      id scr = MSG0(id, hn_cls("NSScreen"), "mainScreen");
      if (scr) sf = MSG0(CGRect, scr, "visibleFrame");
      if (sf.size.height <= 0) { sf.origin.x = 0; sf.origin.y = 0; sf.size.width = 100000; sf.size.height = 100000; }
      double ny = ml.y - fr.size.height - 24.0;           /* window below the pointer */
      if (ny < sf.origin.y) ny = ml.y + 24.0;              /* not enough room below -> above */
      if (ny < sf.origin.y) ny = sf.origin.y;
      CGPoint o = {fr.origin.x, ny};
      ((void (*)(id, SEL, CGPoint))objc_msgSend)(win, hn_sel("setFrameOrigin:"), o);
      fprintf(stderr, "[hn:os] window: repositioned to avoid covering mouse cursor (y %.0f -> %.0f)\n",
              (double)fr.origin.y, ny);
    }
  }

  /* Dock presence policy: ghost/default popup stays accessory (no Dock); hn-presence=app or hn-surface=window gets Dock. */
  g_dock_policy_val = (flags & HN_WIN_FLAG_DOCK_APP) ? 0 : 1;
  MSGI(void, g.app, "setActivationPolicy:", g_dock_policy_val);
  fprintf(stderr, "[hn:os] window: dock policy=%s (%d)\n", g_dock_policy_val == 0 ? "app" : "ghost-accessory", g_dock_policy_val);
  /* Reveal fade-in: skipped when hn-reveal=none (REVEAL_NONE flag). */
  const char *rv_ms_env = getenv("HN_REVEAL_MS");
  if (rv_ms_env && atoi(rv_ms_env) > 0) g_reveal_duration_ms = atoi(rv_ms_env);
  if (!(flags & HN_WIN_FLAG_REVEAL_NONE) && g_reveal_duration_ms > 0) {
    g_reveal_start_ms = hn_now_ms_mono();
    ((void (*)(id, SEL, double))objc_msgSend)(win, hn_sel("setAlphaValue:"), 0.0);
  } else {
    g_reveal_start_ms = -1;
  }
  if (is_panel) {
    ((void (*)(id, SEL, id))objc_msgSend)(win, hn_sel("orderFrontRegardless"), (id)0);
  } else {
  MSG1(void, win, "makeKeyAndOrderFront:", (id)1);
  MSG1(void, g.app, "activateIgnoringOtherApps:", (id)1);
  if (((signed char (*)(id, SEL, SEL))objc_msgSend)(
          g.app, hn_sel("respondsToSelector:"), hn_sel("activate")))
    MSG0(void, g.app, "activate"); /* macOS 14+ cooperative activation */
  }
  MSG1(void, win, "makeFirstResponder:", view);

  g.win = win;
  g.view = view;
  g.open = 1;

  /* Actual content size: the view fills the content area. Read it back so
   * app.width/height and frame.present validation follow the real window. */
  CGRect vf = MSG0(CGRect, view, "frame");
  int32_t aw = (int32_t)(vf.size.width + 0.5);
  int32_t ah = (int32_t)(vf.size.height + 0.5);
  if (aw < 1) aw = width;
  if (ah < 1) ah = height;
  g.w = aw;
  g.h = ah;
  if (out_width) *out_width = aw;
  if (out_height) *out_height = ah;

  int visible = (int)MSG0(signed char, win, "isVisible");
  int key = (int)MSG0(signed char, win, "isKeyWindow");
  int active = (int)MSG0(signed char, g.app, "isActive");
  long wnum = ((long (*)(id, SEL))objc_msgSend)(win, hn_sel("windowNumber"));
  fprintf(stderr,
          "[hn_window] open title=\"%s\" content=%dx%d flags=0x%02x style=%lu "
          "visible=%d key=%d active=%d number=%ld\n",
          title ? title : "hn", aw, ah, (unsigned)flags, style, visible, key,
          active, wnum);
  fflush(stderr);
  hn_pool_pop(pool);
  return 0;
}

void hn_window_close(void) {
  if (!g.win && !g.view && !g.delegate && !g.cg && !g.premul) {
    g.open = 0;
    return;
  }
  int was_open = g.open;
  long wnum = -1;
  id pool = hn_pool_push();
  if (g.win) {
    wnum = ((long (*)(id, SEL))objc_msgSend)(g.win, hn_sel("windowNumber"));
    MSG1(void, g.win, "setDelegate:", (id)NULL);
    MSG1(void, g.win, "orderOut:", (id)NULL);
    MSG0(void, g.win, "close");
    MSG0(void, g.win, "release");
    g.win = NULL;
  }
  if (g.view) {
    MSG0(void, g.view, "release");
    g.view = NULL;
  }
  if (g.delegate) {
    MSG0(void, g.delegate, "release");
    g.delegate = NULL;
  }
  hn_pool_pop(pool);
  if (g.cg) {
    CGImageRelease(g.cg);
    g.cg = NULL;
  }
  if (g.cs) {
    CGColorSpaceRelease(g.cs);
    g.cs = NULL;
  }
  free(g.premul);
  g.premul = NULL;
  g.premul_cap = 0;
  g.open = 0;
  g.dragging = 0;
  g.close_requested = 0;
  g.key_active = 0;
  g.on_event = NULL;
  g.on_close = NULL;
  g.ud = NULL;
  if (was_open) {
    fprintf(stderr, "[hn_window] closed (number=%ld)\n", wnum);
    fflush(stderr);
  }
}

void hn_window_set_title(const char *title) {
  if (!g.win) return;
  id pool = hn_pool_push();
  MSG1(void, g.win, "setTitle:", hn_nsstr(title ? title : ""));
  hn_pool_pop(pool);
}

void hn_window_set_click_through(int on) {
  if (!g.win) return;
  MSGI(void, g.win, "setIgnoresMouseEvents:", on ? 1 : 0);
}

void hn_window_set_cursor(int kind) {
  g.cursor = kind == 1 ? 1 : kind == 2 ? 2 : 0;
  if (g.open) hn_apply_cursor();
}

int hn_window_present(int32_t width, int32_t height, const uint8_t *rgba) {
  if (!g.open || !g.win || !g.view) return -2;
  if (!rgba || width <= 0 || height <= 0 || width != g.w || height != g.h)
    return -2;
  size_t npix = (size_t)width * (size_t)height;
  size_t need = npix * 4;
  if (need > g.premul_cap) {
    /* Old CGImage points at the old buffer: release before realloc. */
    if (g.cg) {
      CGImageRelease(g.cg);
      g.cg = NULL;
    }
    uint8_t *np = (uint8_t *)realloc(g.premul, need);
    if (!np) return -2;
    g.premul = np;
    g.premul_cap = need;
  }
  /* RGBA8 non-premultiplied -> BGRA8 premultiplied. */
  for (size_t i = 0; i < npix; i++) {
    uint32_t r = rgba[i * 4 + 0], gg = rgba[i * 4 + 1], b = rgba[i * 4 + 2],
             a = rgba[i * 4 + 3];
    g.premul[i * 4 + 0] = (uint8_t)((b * a + 127u) / 255u);
    g.premul[i * 4 + 1] = (uint8_t)((gg * a + 127u) / 255u);
    g.premul[i * 4 + 2] = (uint8_t)((r * a + 127u) / 255u);
    g.premul[i * 4 + 3] = (uint8_t)a;
  }
  if (!g.cs) g.cs = CGColorSpaceCreateDeviceRGB();
  if (!g.cs) return -2;
  CGDataProviderRef prov =
      CGDataProviderCreateWithData(NULL, g.premul, need, NULL);
  if (!prov) return -2;
  CGImageRef cg = CGImageCreate(
      (size_t)width, (size_t)height, 8, 32, (size_t)width * 4, g.cs,
      (CGBitmapInfo)(kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little),
      prov, NULL, 0, 0);
  CGDataProviderRelease(prov);
  if (!cg) return -2;
  if (g.cg) CGImageRelease(g.cg);
  g.cg = cg;
  MSGI(void, g.view, "setNeedsDisplay:", 1);
  MSG0(void, g.win, "displayIfNeeded");
  return 0;
}

int hn_window_pump(int timeout_ms) {
  if (!g.open || !g.win || !g.app) return 0;
  id pool = hn_pool_push();
  id NSDate = hn_cls("NSDate");
  id mode = hn_nsstr("kCFRunLoopDefaultMode");
  id lim = timeout_ms > 0
               ? ((id(*)(id, SEL, double))objc_msgSend)(
                     (id)NSDate, hn_sel("dateWithTimeIntervalSinceNow:"),
                     (double)timeout_ms / 1000.0)
               : MSG0(id, NSDate, "distantPast");
  int dispatched = 0;
  for (int i = 0; i < 64; i++) {
    id ev = ((id(*)(id, SEL, unsigned long, id, id, int))objc_msgSend)(
        g.app, hn_sel("nextEventMatchingMask:untilDate:inMode:dequeue:"), ~0UL,
        lim, mode, 1);
    if (!ev) break;
    lim = MSG0(id, NSDate, "distantPast"); /* drain after the first event */
    unsigned long ty = MSG0(unsigned long, ev, "type");
    /* AppKitDefined/SystemDefined/ApplicationDefined/Periodic (13..16) are
     * internal messages; never sendEvent: them (matches hnp_macos.c). */
    if (ty >= 13 && ty <= 16) continue;
    ((void (*)(id, SEL, id))objc_msgSend)(g.app, hn_sel("sendEvent:"), ev);
    dispatched++;
    if (g.close_requested || !g.open) break;
  }
  if (g_reveal_start_ms >= 0 && g.open && g.win) {
    int64_t dt = hn_now_ms_mono() - g_reveal_start_ms;
    if (dt >= g_reveal_duration_ms) {
      ((void (*)(id, SEL, double))objc_msgSend)(g.win, hn_sel("setAlphaValue:"), 1.0);
      g_reveal_start_ms = -1;
    } else if (dt >= 0) {
      double t = (double)dt / (double)g_reveal_duration_ms;
      /* smoothstep ease-out for natural window entrance */
      double ease = t * t * (3.0 - 2.0 * t);
      ((void (*)(id, SEL, double))objc_msgSend)(g.win, hn_sel("setAlphaValue:"), ease);
    }
  }
  hn_pool_pop(pool);
  return dispatched;
}

void hn_window_set_ime_caret(int32_t x, int32_t y, int32_t w, int32_t h) {
  g_caret_x = x; g_caret_y = y; g_caret_w = w; g_caret_h = h;
}

int hn_window_get_position(int32_t *out_x, int32_t *out_y) {
  if (!g.open || !g.win) return 0;
  CGRect fr = MSG0(CGRect, g.win, "frame");
  double ph = hn_primary_screen_height();
  *out_x = (int32_t)(fr.origin.x);
  *out_y = (int32_t)(ph - fr.origin.y - fr.size.height);
  return 1;
}
