/*
 * hn_window.h — M1 native-window backend interface for the hn host.
 *
 * The host (`hn_host.c`) implements the `hn:os/window` / `hn:os/event.next`
 * ABI (engine/README.md, ABI v0.2) on top of this small opaque backend:
 *
 *   hn_window_macos.c   macOS: Cocoa/AppKit through the Objective-C runtime
 *                       (plain C, no .m; linked -framework Cocoa)
 *   hn_window_stub.c    everywhere else / unsupported: open() returns -1
 *
 * One window per process (M1). All calls happen on the process main thread
 * from inside wasm host callbacks; the backend never starts a nested run loop
 * (`[NSApp run]`), it pumps AppKit with nextEventMatchingMask:...:sendEvent:.
 *
 * Coordinates follow the ABI: content-area CSS px, top-left origin, y down.
 * Event text is UTF-8, NUL-terminated implicitly by text_len (not by NUL).
 */
#ifndef HN_WINDOW_H
#define HN_WINDOW_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "../platform/hn_platform.h" /* hnp_key / hnp_cursor values (single source) */

#ifdef __cplusplus
extern "C" {
#endif

/* Window flags (engine/README.md ABI v0.2). */
#define HN_WIN_FLAG_FRAMELESS 0x01
#define HN_WIN_FLAG_TRANSPARENT 0x02
#define HN_WIN_FLAG_CLICK_THROUGH 0x04
#define HN_WIN_FLAG_ALWAYS_ON_TOP 0x08
#define HN_WIN_FLAG_NO_SHADOW 0x10
#define HN_WIN_FLAG_DRAGGABLE 0x20
#define HN_WIN_FLAG_NONACTIVATING 0x40 /* NSPanel nonactivating panel (hn-surface=popup|layer) */
#define HN_WIN_FLAG_DOCK_APP 0x80        /* app presence: Dock icon + Cmd-Tab (NSApplicationActivationPolicyRegular) */
#define HN_WIN_FLAG_REVEAL_NONE 0x100    /* hn-reveal=none: instant show (no alpha fade-in) */
#define HN_WIN_FLAG_GLASS 0x200          /* hn-glass: frosted NSVisualEffectView background + rounded corners */
#define HN_WIN_GLASS_MAT_SHIFT 12        /* bits 12..15: glass material index (0=popover,1=sidebar,2=hud,3=under-window) */

/* window.open x/y sentinel: auto-center on the main screen. */
#define HN_WIN_POS_AUTO (-32768)

/* event.next packet kinds (engine/README.md ABI v0.2). */
#define HN_EV_MOVE 1
#define HN_EV_DOWN 2
#define HN_EV_UP 3
#define HN_EV_SCROLL 4
#define HN_EV_KEY_DOWN 5
#define HN_EV_KEY_UP 6
#define HN_EV_TEXT 7
#define HN_EV_FOCUS_IN 8
#define HN_EV_FOCUS_OUT 9

/* Modifier bits (HN_MOD_*; same values as Sources/CHtmlNative/include/hn.h). */
#define HN_MOD_SHIFT 1
#define HN_MOD_CTRL 2
#define HN_MOD_ALT 4
#define HN_MOD_META 8

/* Upper bounds of the host-side event queue and per-event text payload. */
#define HN_EVENT_QUEUE_CAP 256
#define HN_EVENT_TEXT_MAX 256

/* One input event in host queue / backend callback form. */
typedef struct {
  int32_t kind; /* HN_EV_* */
  float x, y;   /* content CSS px, top-left origin, y down */
  float dx, dy; /* scroll: pixels, +right / +down */
  int32_t key;  /* down/up: 0=left 1=middle 2=right; key: hnp_key */
  int32_t mods; /* HN_MOD_* bits */
  int32_t text_len;
  uint8_t text[HN_EVENT_TEXT_MAX];
} hn_event_t;

typedef void (*hn_window_event_fn)(void *ud, const hn_event_t *ev);
typedef void (*hn_window_close_fn)(void *ud);

/* 1 when this build has a real window backend (macOS), 0 for the stub. */
int hn_window_supported(void);

/* Create the window. Returns 0 / -1 (unsupported) / -2 (failure, err filled).
 * `on_event` receives input events; `on_close` fires when the user asks to
 * close (close button, Esc, Cmd+W/Cmd+Q) — the host turns that into
 * event.next() == -1. out_width/out_height receive the actual content size
 * (CSS px), which may differ from the request only in degenerate cases. */
int hn_window_open(const char *title, int32_t width, int32_t height,
                   int32_t flags, int32_t x, int32_t y,
                   hn_window_event_fn on_event, hn_window_close_fn on_close,
                   void *ud, int32_t *out_width, int32_t *out_height, char *err,
                   size_t err_cap);

int hn_window_is_open(void);
void hn_window_close(void); /* idempotent; releases the NSWindow */

void hn_window_set_title(const char *title);
void hn_window_set_click_through(int on);
void hn_window_set_cursor(int kind); /* 0 default / 1 pointer / 2 text */
void hn_window_set_ime_caret(int32_t x, int32_t y, int32_t w, int32_t h); /* IME candidate anchor in content CSS px */
int hn_window_get_position(int32_t *out_x, int32_t *out_y); /* top-left screen coords; 1=ok, 0=closed */
double hn_window_get_alpha(void);            /* current window alpha (0..1) */
int hn_window_dock_policy(void);             /* 0=regular(Dock), 1=accessory(no Dock), -1 if unknown */

/* Present one RGBA8 non-premultiplied frame (w*h*4). 0 = ok, -2 = failure. */
int hn_window_present(int32_t width, int32_t height, const uint8_t *rgba);

/* Pump native events for up to timeout_ms (0 = non-blocking). Returns the
 * number of native events dispatched (0 = timeout). May invoke on_event /
 * on_close before returning. */
int hn_window_pump(int timeout_ms);

#ifdef __cplusplus
}
#endif

#endif /* HN_WINDOW_H */
