/*
 * hn_window_stub.c — no-window backend (non-macOS / unsupported platforms).
 *
 * `hn:os/app.interactive` can still be 1 with `--events` (headless synthetic
 * event script), but `hn:os/window.open` returns -1: no window capability.
 */
#include "hn_window.h"

#include <stdio.h>

int hn_window_supported(void) { return 0; }

int hn_window_open(const char *title, int32_t width, int32_t height,
                   int32_t flags, int32_t x, int32_t y,
                   hn_window_event_fn on_event, hn_window_close_fn on_close,
                   void *ud, int32_t *out_width, int32_t *out_height, char *err,
                   size_t err_cap) {
  (void)title;
  (void)width;
  (void)height;
  (void)flags;
  (void)x;
  (void)y;
  (void)on_event;
  (void)on_close;
  (void)ud;
  (void)out_width;
  (void)out_height;
  if (err && err_cap > 0) snprintf(err, err_cap, "no window backend on this platform");
  return -1;
}

int hn_window_is_open(void) { return 0; }
void hn_window_close(void) {}
void hn_window_set_title(const char *title) { (void)title; }
void hn_window_set_click_through(int on) { (void)on; }
void hn_window_set_cursor(int kind) { (void)kind; }
int hn_window_present(int32_t width, int32_t height, const uint8_t *rgba) {
  (void)width;
  (void)height;
  (void)rgba;
  return -1;
}
int hn_window_pump(int timeout_ms) {
  (void)timeout_ms;
  return 0;
}

void hn_window_set_ime_caret(int32_t x, int32_t y, int32_t w, int32_t h) { (void)x; (void)y; (void)w; (void)h; }

int hn_window_get_position(int32_t *out_x, int32_t *out_y) { (void)out_x; (void)out_y; return 0; }

double hn_window_get_alpha(void) { return 1.0; }
int hn_window_dock_policy(void) { return 1; }
