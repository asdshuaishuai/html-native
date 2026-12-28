/*
 * cocoa_probe.c — deterministic in-process acceptance for the macOS window
 * backend (host/hn_window_macos.c), runnable without OS-level accessibility /
 * an unlocked desktop.
 *
 * Covers:
 *   - window creation: content size, titled vs frameless style, flags
 *     (transparent / always-on-top / no-shadow / click-through / draggable)
 *   - frame presentation: RGBA -> BGRA premultiplied -> CGImage -> drawRect
 *     orientation, opaque pixels, transparent alpha preservation
 *   - input path: synthetic NSEvents posted through NSApp / delivered to the
 *     view -> host callbacks: move/up/down, right/other buttons, scroll sign,
 *     key mapping + UTF-8 text, modifiers, Esc / Cmd+W / windowShouldClose
 *
 * It includes the backend source directly (no main in that file) so it can
 * inspect the live NSWindow for flag/style assertions and cache the view
 * bitmap for pixel checks.
 *
 * Build/run: see spikes/window/run_e2e.sh (binary: spikes/window/_build/cocoa_probe).
 */
#include "../../host/hn_window_macos.c"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int g_pass = 0;
static int g_fail = 0;

static void check(int cond, const char *what) {
  if (cond) {
    g_pass++;
    printf("PROBE ok   %s\n", what);
  } else {
    g_fail++;
    printf("PROBE FAIL %s\n", what);
  }
}

static void checkf(int cond, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void checkf(int cond, const char *fmt, ...) {
  char buf[512];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  check(cond, buf);
}

/* ---- captured events ---- */
#define PROBE_EV_MAX 128
static hn_event_t g_ev[PROBE_EV_MAX];
static int g_ev_n;
static int g_close_n;

static void probe_on_event(void *ud, const hn_event_t *ev) {
  (void)ud;
  if (g_ev_n < PROBE_EV_MAX) g_ev[g_ev_n++] = *ev;
}
static void probe_on_close(void *ud) {
  (void)ud;
  g_close_n++;
}
static void reset_capture(void) {
  g_ev_n = 0;
  g_close_n = 0;
}

/* Find an event in the capture queue by kind plus optional key / CSS position.
 * Some system mouse events (e.g. a stray mouseMoved delivered when the window
 * appears under the cursor) can be interleaved with our synthetic events, so
 * assertions look for the expected event instead of requiring an exact count.
 * Returns index or -1. want_key < 0 skips key check; want_xy == 0 skips position. */
static int ev_find(int from, int kind, int want_key, int want_xy, double wx,
                   double wy) {
  for (int i = from; i < g_ev_n; i++) {
    const hn_event_t *e = &g_ev[i];
    if (e->kind != kind) continue;
    if (want_key >= 0 && e->key != want_key) continue;
    if (want_xy) {
      double dx = (double)e->x - wx;
      double dy = (double)e->y - wy;
      if (dx < 0) dx = -dx;
      if (dy < 0) dy = -dy;
      if (dx > 0.01 || dy > 0.01) continue;
    }
    return i;
  }
  return -1;
}

static int ev_find_scroll(int from, float want_dy, float want_dx) {
  for (int i = from; i < g_ev_n; i++) {
    if (g_ev[i].kind == HN_EV_SCROLL && g_ev[i].dy == want_dy && g_ev[i].dx == want_dx)
      return i;
  }
  return -1;
}

static int ev_find_key(int from, int kind, int want_key, int want_mods,
                       int want_tlen, char want_ch) {
  for (int i = from; i < g_ev_n; i++) {
    const hn_event_t *e = &g_ev[i];
    if (e->kind != kind) continue;
    if (want_key >= 0 && e->key != want_key) continue;
    if (want_mods >= 0 && e->mods != want_mods) continue;
    if (want_tlen >= 0 && e->text_len != want_tlen) continue;
    if (want_ch && !(e->text_len > 0 && (char)e->text[0] == want_ch)) continue;
    return i;
  }
  return -1;
}

/* ---- frame pattern + snapshot helpers ---- */
static uint8_t *make_pattern(int w, int h, int transparent) {
  uint8_t *buf = (uint8_t *)calloc((size_t)w * (size_t)h * 4, 1);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      uint8_t *p = buf + ((size_t)y * (size_t)w + (size_t)x) * 4;
      uint8_t r = transparent ? 0 : 10, gg = transparent ? 0 : 20,
              b = transparent ? 0 : 30, a = transparent ? 0 : 255;
      if (x < 64 && y < 64) {
        r = 255; gg = 0; b = 0; a = 255;
      } else if (x >= w - 64 && y < 64) {
        r = 0; gg = 255; b = 0; a = 255;
      } else if (x < 64 && y >= h - 64) {
        r = 0; gg = 0; b = 255; a = 255;
      } else if (x >= w - 64 && y >= h - 64) {
        r = transparent ? 0 : 255;
        gg = transparent ? 0 : 255;
        b = transparent ? 0 : 0;
        a = transparent ? 0 : 255;
      }
      if (x >= w / 2 - 8 && x < w / 2 + 8 && y >= h / 2 - 8 && y < h / 2 + 8) {
        r = 255; gg = 0; b = 0; a = transparent ? 128 : 255;
      }
      p[0] = r; p[1] = gg; p[2] = b; p[3] = a;
    }
  }
  return buf;
}

static id g_snap_rep;
static int snap_view(int w, int h, unsigned char **data, long *bpr, long *bpp) {
  if (g_snap_rep) {
    MSG0(void, g_snap_rep, "release");
    g_snap_rep = NULL;
  }
  id rep = MSG0(id, hn_cls("NSBitmapImageRep"), "alloc");
  rep = ((id(*)(id, SEL, unsigned char **, long, long, long, long, long, long,
                  id, long, long, long))objc_msgSend)(
      rep, hn_sel("initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:"
                  "samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bitmapFormat:"
                  "bytesPerRow:bitsPerPixel:"),
      NULL, (long)w, (long)h, 8L, 4L, 1L, 0L, hn_nsstr("NSDeviceRGBColorSpace"),
      0L, 0L, 0L);
  if (!rep) return 0;
  CGRect r = {{0, 0}, {(double)w, (double)h}};
  ((void (*)(id, SEL, CGRect, id))objc_msgSend)(
      g.view, hn_sel("cacheDisplayInRect:toBitmapImageRep:"), r, rep);
  g_snap_rep = rep;
  *data = ((unsigned char *(*)(id, SEL))objc_msgSend)(rep, hn_sel("bitmapData"));
  *bpr = ((long (*)(id, SEL))objc_msgSend)(rep, hn_sel("bytesPerRow"));
  *bpp = ((long (*)(id, SEL))objc_msgSend)(rep, hn_sel("samplesPerPixel"));
  return *data != NULL;
}

static void snap_px(const unsigned char *data, long bpr, long bpp, int x, int y,
                    int out[4]) {
  const unsigned char *p = data + (size_t)y * (size_t)bpr + (size_t)x * (size_t)bpp;
  for (int i = 0; i < 4; i++) out[i] = i < bpp ? (int)p[i] : 0;
}

/* ---- synthetic events ---- */
static id make_mouse(unsigned long type, double wx, double wy,
                     unsigned long flags, long click_count) {
  double ts = ((double (*)(id, SEL))objc_msgSend)(
      hn_cls("NSDate"), hn_sel("timeIntervalSinceReferenceDate"));
  long wnum = ((long (*)(id, SEL))objc_msgSend)(g.win, hn_sel("windowNumber"));
  return ((id(*)(id, SEL, unsigned long, CGPoint, unsigned long, double, long,
                 id, long, long, float))objc_msgSend)(
      hn_cls("NSEvent"),
      hn_sel("mouseEventWithType:location:modifierFlags:timestamp:windowNumber:"
             "context:eventNumber:clickCount:pressure:"),
      type, CGPointMake(wx, wy), flags, ts, wnum, (id)NULL, 0L, click_count,
      1.0f);
}

static id make_key(unsigned long type, unsigned short keycode,
                   unsigned long flags, const char *chars) {
  double ts = ((double (*)(id, SEL))objc_msgSend)(
      hn_cls("NSDate"), hn_sel("timeIntervalSinceReferenceDate"));
  long wnum = ((long (*)(id, SEL))objc_msgSend)(g.win, hn_sel("windowNumber"));
  id s = hn_nsstr(chars ? chars : "");
  return ((id(*)(id, SEL, unsigned long, CGPoint, unsigned long, double, long,
                 id, id, id, signed char, unsigned short))objc_msgSend)(
      hn_cls("NSEvent"),
      hn_sel("keyEventWithType:location:modifierFlags:timestamp:windowNumber:"
             "context:characters:charactersIgnoringModifiers:isARepeat:keyCode:"),
      type, CGPointMake(0, 0), flags, ts, wnum, (id)NULL, s, s, 0, keycode);
}

static void post_event(id ev) {
  ((void (*)(id, SEL, id, int))objc_msgSend)(g.app, hn_sel("postEvent:atStart:"),
                                            ev, 0);
  hn_window_pump(100);
  hn_window_pump(20);
}

static void push_mouse(unsigned long type, double wx, double wy,
                       unsigned long flags) {
  id ev = make_mouse(type, wx, wy, flags, 1);
  if (ev) post_event(ev);
}

/* Convert CSS (x,y) to a window location for a view at window origin (0,0). */
static double css_to_win_y(double css_y) { return (double)g.h - css_y; }


/* Query WindowServer (CGWindowList) for this process's on-screen windows:
 * proves the NSWindow really made it onto the desktop even when the session is
 * locked / screencapture only shows wallpaper. Returns count; first match's
 * properties are written out. */
static int own_window_info(int *onscreen, int *layer, double *bw, double *bh,
                           char *name, size_t name_cap) {
  int found = 0;
  pid_t me = getpid();
  if (name && name_cap) name[0] = 0;
  CFArrayRef arr = CGWindowListCopyWindowInfo(
      kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
      kCGNullWindowID);
  if (!arr) return 0;
  CFIndex n = CFArrayGetCount(arr);
  for (CFIndex i = 0; i < n; i++) {
    CFDictionaryRef d = (CFDictionaryRef)CFArrayGetValueAtIndex(arr, i);
    CFNumberRef pidref = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowOwnerPID);
    int pid = 0;
    if (!pidref || !CFNumberGetValue(pidref, kCFNumberIntType, &pid) || pid != me)
      continue;
    found++;
    if (found == 1) {
      CFNumberRef lref = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowLayer);
      int lay = -1;
      if (lref) CFNumberGetValue(lref, kCFNumberIntType, &lay);
      CFDictionaryRef bref = (CFDictionaryRef)CFDictionaryGetValue(d, kCGWindowBounds);
      CGRect br = {{0, 0}, {0, 0}};
      if (bref) CGRectMakeWithDictionaryRepresentation(bref, &br);
      CFNumberRef onref = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowIsOnscreen);
      int ons = -1;
      if (onref) CFNumberGetValue(onref, kCFNumberIntType, &ons);
      if (onscreen) *onscreen = ons;
      if (layer) *layer = lay;
      if (bw) *bw = (double)br.size.width;
      if (bh) *bh = (double)br.size.height;
      if (name && name_cap) {
        name[0] = 0;
        CFStringRef nm = (CFStringRef)CFDictionaryGetValue(d, kCGWindowName);
        if (nm) CFStringGetCString(nm, name, (CFIndex)name_cap, kCFStringEncodingUTF8);
      }
    }
  }
  CFRelease(arr);
  return found;
}


/* Wait for WindowServer to list our window (a fresh window appears a beat after
 * makeKeyAndOrderFront:). CI runners can be slow, so poll up to ~1.8s instead of
 * relying on a fixed sleep; returns the last own_window_info() match count. */
static int wait_own_window(int *onscreen, int *layer, double *bw, double *bh,
                           char *name, size_t name_cap, int need_layer) {
  int found = 0;
  for (int i = 0; i < 60; i++) {
    found = own_window_info(onscreen, layer, bw, bh, name, name_cap);
    if (found >= 1 && onscreen && *onscreen == 1 &&
        (need_layer < 0 || (layer && *layer == need_layer)))
      return found;
    hn_window_pump(20);
    usleep(30000);
  }
  return found;
}

/* Save an NSBitmapImageRep snapshot as PNG (visual evidence of what the real
 * NSView drew). Returns 1 on success. */
static int save_png(id rep, const char *path) {
  id data = ((id(*)(id, SEL, unsigned long, id))objc_msgSend)(
      rep, hn_sel("representationUsingType:properties:"), 4UL, (id)NULL);
  if (!data) return 0;
  unsigned long n = ((unsigned long (*)(id, SEL))objc_msgSend)(data, hn_sel("length"));
  const void *bytes = ((const void *(*)(id, SEL))objc_msgSend)(data, hn_sel("bytes"));
  FILE *f = fopen(path, "wb");
  if (!f) return 0;
  size_t w = fwrite(bytes, 1, (size_t)n, f);
  fclose(f);
  return w == (size_t)n;
}

int main(int argc, char **argv) {
  const char *snap_dir = argc > 1 ? argv[1] : NULL;
  /* Start from a clean state. */
  hn_window_close();

  /* ================= Phase A: titled window, opaque frame, input ========= */
  printf("== A. titled window + opaque presentation\n");
  int32_t ow = 0, oh = 0;
  char err[256] = {0};
  int rc = hn_window_open("hn cocoa probe", 320, 200, 0, HN_WIN_POS_AUTO,
                          HN_WIN_POS_AUTO, probe_on_event, probe_on_close,
                          NULL, &ow, &oh, err, sizeof(err));
  checkf(rc == 0, "window.open titled -> 0 (rc=%d err=%s)", rc, err);
  checkf(ow == 320 && oh == 200, "content size 320x200 (got %dx%d)", ow, oh);
  check(hn_window_supported() == 1, "hn_window_supported() == 1");
  check(hn_window_is_open() == 1, "hn_window_is_open() == 1");
  check(g.win != NULL && g.view != NULL, "NSWindow/NSView created");
  unsigned long style = MSG0(unsigned long, g.win, "styleMask");
  checkf((style & 7UL) == 7UL && (style & 8UL) == 0,
         "titled style = Titled|Closable|Miniaturizable, not Resizable (0x%lx)",
         style);
  CGRect vf = MSG0(CGRect, g.view, "frame");
  checkf(vf.origin.x == 0 && vf.origin.y == 0 && vf.size.width == 320 &&
             vf.size.height == 200,
         "content view frame = (0,0,320,200) (got %.0f,%.0f %.0fx%.0f)",
         (double)vf.origin.x, (double)vf.origin.y, (double)vf.size.width,
         (double)vf.size.height);
  int visible = (int)MSG0(signed char, g.win, "isVisible");
  check(visible == 1, "window visible (isVisible=1)");
  fprintf(stderr, "[probe] NSApp isActive=%d isKeyWindow=%d (locked/background "
                  "session may keep these 0; synthetic sendEvent still routes)\n",
          (int)MSG0(signed char, g.app, "isActive"),
          (int)MSG0(signed char, g.win, "isKeyWindow"));
  {
    /* WindowServer lists a fresh window a beat after makeKeyAndOrderFront:. */
    int ons = -1, lay = -1;
    double bw = 0, bh = 0;
    char wname[128];
    int found = wait_own_window(&ons, &lay, &bw, &bh, wname, sizeof(wname), 0);
    checkf(found >= 1 && ons == 1 && lay == 0,
           "WindowServer: titled window on screen, normal layer 0 (found=%d onscreen=%d layer=%d)",
           found, ons, lay);
    checkf(bw == 320.0 && bh > 200.0,
           "WindowServer: titled window frame = 320 wide, content 200 + titlebar (got %.0fx%.0f)",
           bw, bh);
    if (wname[0]) printf("PROBE info window server name=\"%s\"\n", wname);
  }

  /* present + snapshot */
  uint8_t *opaque = make_pattern(320, 200, 0);
  check(hn_window_present(320, 200, opaque) == 0, "present opaque RGBA frame -> 0");
  check(hn_window_present(320, 199, opaque) == -2,
        "present wrong size -> -2");
  unsigned char *data = NULL;
  long bpr = 0, bpp = 0;
  check(snap_view(320, 200, &data, &bpr, &bpp), "view snapshot available");
  int px[4];
  snap_px(data, bpr, bpp, 10, 10, px);
  checkf(px[0] == 255 && px[1] == 0 && px[2] == 0 && px[3] == 255,
         "snapshot top-left = red (got %d,%d,%d,%d)", px[0], px[1], px[2], px[3]);
  snap_px(data, bpr, bpp, 310, 10, px);
  checkf(px[0] == 0 && px[1] == 255 && px[2] == 0 && px[3] == 255,
         "snapshot top-right = green (got %d,%d,%d,%d)", px[0], px[1], px[2], px[3]);
  snap_px(data, bpr, bpp, 10, 190, px);
  checkf(px[0] == 0 && px[1] == 0 && px[2] == 255 && px[3] == 255,
         "snapshot bottom-left = blue (got %d,%d,%d,%d)", px[0], px[1], px[2], px[3]);
  snap_px(data, bpr, bpp, 310, 190, px);
  checkf(px[0] == 255 && px[1] == 255 && px[2] == 0 && px[3] == 255,
         "snapshot bottom-right = yellow (got %d,%d,%d,%d)", px[0], px[1], px[2], px[3]);
  snap_px(data, bpr, bpp, 160, 100, px);
  checkf(px[0] == 255 && px[1] == 0 && px[2] == 0 && px[3] == 255,
         "snapshot center = red (got %d,%d,%d,%d)", px[0], px[1], px[2], px[3]);
  if (snap_dir) {
    char path[512];
    snprintf(path, sizeof(path), "%s/cocoa-probe-opaque.png", snap_dir);
    checkf(save_png(g_snap_rep, path), "saved NSView snapshot -> %s", path);
    printf("PROBE info snapshot=%s\n", path);
  }
  free(opaque);

  /* ---- input: mouse ---- */
  reset_capture();
  push_mouse(1 /* leftMouseDown */, 100, css_to_win_y(50), 0);
  checkf(ev_find(0, HN_EV_DOWN, 0, 1, 100, 50) >= 0,
         "mouseDown at CSS (100,50) -> down button 0 (n=%d)", g_ev_n);

  reset_capture();
  push_mouse(2 /* leftMouseUp */, 100, css_to_win_y(50), 0);
  checkf(ev_find(0, HN_EV_UP, 0, 1, 100, 50) >= 0,
         "mouseUp at CSS (100,50) -> up button 0 (n=%d)", g_ev_n);

  reset_capture();
  push_mouse(5 /* mouseMoved */, 60, css_to_win_y(40), 0);
  int moved_via = 0;
  int mv_i = ev_find(0, HN_EV_MOVE, -1, 1, 60, 40);
  if (mv_i < 0) {
    /* Locked/background session: synthetic mouseMoved is not routed to the
     * view by sendEvent:; deliver the same NSEvent to the view callback to
     * exercise the capture path deterministically. */
    id ev = make_mouse(5, 60, css_to_win_y(40), 0, 1);
    ((void (*)(id, SEL, id))objc_msgSend)(g.view, hn_sel("mouseMoved:"), ev);
    moved_via = 1;
    mv_i = ev_find(0, HN_EV_MOVE, -1, 1, 60, 40);
  }
  checkf(mv_i >= 0,
         "mouseMoved at CSS (60,40) -> move (n=%d%s)",
         g_ev_n, moved_via ? " [direct view delivery]" : "");

  reset_capture();
  push_mouse(6 /* leftMouseDragged */, 70, css_to_win_y(45), 0);
  checkf(ev_find(0, HN_EV_MOVE, -1, 1, 70, 45) >= 0,
         "mouseDragged at CSS (70,45) -> move (n=%d)", g_ev_n);

  reset_capture();
  push_mouse(3 /* rightMouseDown */, 50, css_to_win_y(100), 0);
  push_mouse(4 /* rightMouseUp */, 50, css_to_win_y(100), 0);
  {
    int di = ev_find(0, HN_EV_DOWN, 2, 1, 50, 100);
    int ui = di >= 0 ? ev_find(di + 1, HN_EV_UP, 2, 0, 0, 0) : -1;
    checkf(di >= 0 && ui >= 0,
           "rightMouseDown/Up -> down/up button 2 (n=%d down=%d up=%d)", g_ev_n,
           di >= 0, ui >= 0);
  }

  reset_capture();
  push_mouse(25 /* otherMouseDown */, 40, css_to_win_y(120), 0);
  push_mouse(26 /* otherMouseUp */, 40, css_to_win_y(120), 0);
  {
    int di = ev_find(0, HN_EV_DOWN, 1, 1, 40, 120);
    int ui = di >= 0 ? ev_find(di + 1, HN_EV_UP, 1, 0, 0, 0) : -1;
    checkf(di >= 0 && ui >= 0,
           "otherMouseDown/Up -> down/up button 1 [middle] (n=%d down=%d up=%d)",
           g_ev_n, di >= 0, ui >= 0);
  }

  /* ---- input: scroll (ABI: +dy = down, +dx = right; Cocoa positive = up) --- */
  reset_capture();
  {
    CGEventRef cge = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 2, -1, 0);
    id sev = ((id(*)(id, SEL, CGEventRef))objc_msgSend)(hn_cls("NSEvent"), hn_sel("eventWithCGEvent:"), cge);
    CFRelease(cge);
    check(sev != NULL, "synthetic scroll event created (wheel down)");
    if (sev) {
      ((void (*)(id, SEL, id))objc_msgSend)(g.view, hn_sel("scrollWheel:"), sev);
    }
    int si = ev_find_scroll(0, 16.0f, 0.0f);
    checkf(si >= 0,
           "wheel down -> scroll dy=+16 at (%.1f,%.1f) (got n=%d)",
           si >= 0 ? (double)g_ev[si].x : 0, si >= 0 ? (double)g_ev[si].y : 0, g_ev_n);
  }
  reset_capture();
  {
    CGEventRef cge = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 2, 1, 0);
    id sev = ((id(*)(id, SEL, CGEventRef))objc_msgSend)(hn_cls("NSEvent"), hn_sel("eventWithCGEvent:"), cge);
    CFRelease(cge);
    if (sev) ((void (*)(id, SEL, id))objc_msgSend)(g.view, hn_sel("scrollWheel:"), sev);
    int siu = ev_find_scroll(0, -16.0f, 0.0f);
    checkf(siu >= 0, "wheel up -> scroll dy=-16 (n=%d)", g_ev_n);
  }

  /* ---- input: keys ---- */
  reset_capture();
  post_event(make_key(10 /* keyDown */, 0 /* a */, 0, "a"));
  checkf(ev_find_key(0, HN_EV_KEY_DOWN, HNP_KEY_PRINTABLE, 0, 1, 'a') >= 0,
         "keyDown 'a' -> key=PRINTABLE(26) text=\"a\" mods=0 (n=%d)", g_ev_n);

  reset_capture();
  post_event(make_key(11 /* keyUp */, 0, 0, "a"));
  checkf(ev_find_key(0, HN_EV_KEY_UP, HNP_KEY_PRINTABLE, -1, 0, 0) >= 0,
         "keyUp 'a' -> key=PRINTABLE(26), no text (n=%d)", g_ev_n);

  reset_capture();
  post_event(make_key(10, 0, NS_MOD_SHIFT, "A"));
  checkf(ev_find_key(0, HN_EV_KEY_DOWN, -1, HN_MOD_SHIFT, 1, 'A') >= 0,
         "shift+'a' -> mods=1 text=\"A\" (n=%d)", g_ev_n);

  reset_capture();
  post_event(make_key(10, 36 /* return */, 0, "\r"));
  post_event(make_key(10, 53 /* escape */, 0, "\x1b"));
  {
    /* Esc is a host-level shortcut after IME routing: it requests close without
     * emitting a KEY_DOWN event. Verify Return still maps to HNP_KEY_RETURN and
     * Esc triggers on_close. */
    int ri = ev_find_key(0, HN_EV_KEY_DOWN, HNP_KEY_RETURN, -1, -1, 0);
    checkf(ri >= 0 && g_close_n >= 1,
           "return key -> HNP_KEY_RETURN(2); Esc -> on_close (close=%d) (n=%d ret=%d)",
           g_close_n, g_ev_n, ri >= 0);
  }
  /* Esc works even if the window is not key; our post_event sends keyDown to
   * the first responder. Some sessions deliver the Esc event a beat later. */
  if (g_close_n == 0) {
    post_event(make_key(10, 53, 0, "\x1b"));
  }
  check(g_close_n >= 1, "Esc keyDown -> on_close (close request)");
  check((int)MSG0(signed char, g.win, "isVisible") == 1,
        "window stays open after close request (host closes after guest exits)");
  hn_window_close();
  check(hn_window_is_open() == 0, "hn_window_close() -> not open");
  check(g.win == NULL && g.view == NULL, "window/view references released");
  if (g_snap_rep) { MSG0(void, g_snap_rep, "release"); g_snap_rep = NULL; }

  /* ================= Phase B: transparent frameless flags ================ */
  printf("== B. transparent/frameless flags + alpha preservation\n");
  reset_capture();
  int nflags = HN_WIN_FLAG_FRAMELESS | HN_WIN_FLAG_TRANSPARENT |
               HN_WIN_FLAG_CLICK_THROUGH | HN_WIN_FLAG_ALWAYS_ON_TOP |
               HN_WIN_FLAG_NO_SHADOW | HN_WIN_FLAG_DRAGGABLE;
  rc = hn_window_open("hn transparent probe", 320, 200, nflags, HN_WIN_POS_AUTO,
                      HN_WIN_POS_AUTO, probe_on_event, probe_on_close, NULL, &ow,
                      &oh, err, sizeof(err));
  checkf(rc == 0 && ow == 320 && oh == 200, "open transparent flags -> 0 (rc=%d)", rc);
  style = MSG0(unsigned long, g.win, "styleMask");
  check(style == 0, "frameless styleMask == 0");
  check((int)MSG0(signed char, g.win, "isOpaque") == 0, "transparent -> isOpaque=0");
  check((long)MSG0(long, g.win, "level") == 3, "always-on-top -> level=3 (floating)");
  check((int)MSG0(signed char, g.win, "hasShadow") == 0, "no-shadow -> hasShadow=0");
  check((int)MSG0(signed char, g.win, "ignoresMouseEvents") == 1,
        "click-through -> ignoresMouseEvents=1");
  check((int)MSG0(signed char, g.win, "isMovableByWindowBackground") == 1,
        "draggable -> movableByWindowBackground=1");
  {
    /* Let WindowServer settle after Phase A's close before listing windows. */
    int ons = -1, lay = -1;
    double bw = 0, bh = 0;
    char wname[128];
    int found = wait_own_window(&ons, &lay, &bw, &bh, wname, sizeof(wname), 3);
    checkf(found >= 1 && ons == 1,
           "WindowServer CGWindowList: own window on screen (found=%d onscreen=%d layer=%d)",
           found, ons, lay);
    checkf(lay == 3,
           "WindowServer: floating level layer=3 for always-on-top (got %d)", lay);
    checkf(bw == 320.0 && bh == 200.0,
           "WindowServer: frameless window bounds = 320x200 content (got %.0fx%.0f)",
           bw, bh);
    if (wname[0]) printf("PROBE info window server name=\"%s\"\n", wname);
  }
  uint8_t *alpha = make_pattern(320, 200, 1);
  check(hn_window_present(320, 200, alpha) == 0, "present RGBA alpha frame -> 0");
  data = NULL;
  check(snap_view(320, 200, &data, &bpr, &bpp), "transparent snapshot available");
  snap_px(data, bpr, bpp, 10, 10, px);
  checkf(px[0] == 255 && px[3] == 255, "opaque red pixel stays (255,0,0,255) (got %d,%d,%d,%d)",
         px[0], px[1], px[2], px[3]);
  snap_px(data, bpr, bpp, 310, 190, px);
  checkf(px[3] == 0, "transparent bottom-right alpha=0 (got %d,%d,%d,%d)", px[0],
         px[1], px[2], px[3]);
  snap_px(data, bpr, bpp, 160, 100, px);
  checkf(px[3] >= 120 && px[3] <= 136 && px[0] >= 100,
         "semi-transparent center preserves alpha ~128 with red (got %d,%d,%d,%d)",
         px[0], px[1], px[2], px[3]);
  if (snap_dir) {
    char path[512];
    snprintf(path, sizeof(path), "%s/cocoa-probe-alpha.png", snap_dir);
    checkf(save_png(g_snap_rep, path), "saved transparent NSView snapshot -> %s", path);
    printf("PROBE info snapshot=%s\n", path);
  }
  hn_window_close();
  if (g_snap_rep) { MSG0(void, g_snap_rep, "release"); g_snap_rep = NULL; }
  free(alpha);

  /* ================= Phase C: close button (windowShouldClose) =========== */
  printf("== C. close button -> windowShouldClose\n");
  reset_capture();
  rc = hn_window_open("hn close probe", 200, 120, 0, HN_WIN_POS_AUTO,
                      HN_WIN_POS_AUTO, probe_on_event, probe_on_close, NULL, &ow,
                      &oh, err, sizeof(err));
  check(rc == 0, "open titled window for close-button test");
  ((void (*)(id, SEL, id))objc_msgSend)(g.win, hn_sel("performClose:"), (id)NULL);
  checkf(g_close_n == 1, "performClose -> delegate windowShouldClose -> on_close (n=%d)",
         g_close_n);
  check((int)MSG0(signed char, g.win, "isVisible") == 1 &&
            hn_window_is_open() == 1,
        "window remains visible/open after close request (deferred to event loop)");
  hn_window_close();

  /* ================= Phase D: Cmd+W ====================================== */
  printf("== D. Cmd+W\n");
  reset_capture();
  rc = hn_window_open("hn cmdw probe", 200, 120, 0, HN_WIN_POS_AUTO,
                      HN_WIN_POS_AUTO, probe_on_event, probe_on_close, NULL, &ow,
                      &oh, err, sizeof(err));
  check(rc == 0, "open titled window for Cmd+W test");
  /* Cmd+W is a host-level shortcut (close request, no KEY_DOWN to the guest after
   * IME routing). Verify meta modifier mapping on Cmd+A (non-intercepted meta
   * shortcut) instead: mods=8, key=PRINTABLE, no text payload. */
  post_event(make_key(10, 0 /* a */, NS_MOD_META, "a"));
  checkf(ev_find_key(0, HN_EV_KEY_DOWN, HNP_KEY_PRINTABLE, HN_MOD_META, 0, 0) >= 0,
         "Cmd+A -> keyDown mods=8, no text (n=%d)", g_ev_n);
  reset_capture();
  post_event(make_key(10, 13 /* w */, NS_MOD_META, "w"));
  checkf(g_close_n == 1, "Cmd+W -> on_close (n=%d)", g_close_n);
  hn_window_close();

  /* ================= Phase E: drag path (no OS mouse; smoke) ============= */
  printf("== E. draggable metadata\n");
  reset_capture();
  rc = hn_window_open("hn drag probe", 200, 120, HN_WIN_FLAG_DRAGGABLE,
                      HN_WIN_POS_AUTO, HN_WIN_POS_AUTO, probe_on_event,
                      probe_on_close, NULL, &ow, &oh, err, sizeof(err));
  check(rc == 0, "open draggable window");
  check((int)MSG0(signed char, g.view, "mouseDownCanMoveWindow") == 0,
        "view mouseDownCanMoveWindow=0 (drag handled in mouseDragged:, not AppKit)");
  post_event(make_mouse(1, 80, css_to_win_y(60), 0, 1));
  post_event(make_mouse(6, 90, css_to_win_y(60), 0, 1));
  post_event(make_mouse(2, 90, css_to_win_y(60), 0, 1));
  {
    int di = ev_find(0, HN_EV_DOWN, 0, 1, 80, 60);
    int mi2 = di >= 0 ? ev_find(di + 1, HN_EV_MOVE, -1, 1, 90, 60) : -1;
    int ui = mi2 >= 0 ? ev_find(mi2 + 1, HN_EV_UP, -1, 1, 90, 60) : -1;
    checkf(di >= 0 && mi2 >= 0 && ui >= 0,
           "drag sequence delivers down/move/up (n=%d down=%d move=%d up=%d)", g_ev_n,
           di >= 0, mi2 >= 0, ui >= 0);
  }
  hn_window_close();

  printf("PROBE RESULT: %d passed, %d failed\n", g_pass, g_fail);
  return g_fail ? 1 : 0;
}
