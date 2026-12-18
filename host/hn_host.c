/*
 * hn_host.c — Phase 0 thin host for the MoonBit/wasm hn engine.
 *
 * Loads a wasm32-wasi command module (`_start`), wires WASI preview1 + the
 * hn:os imports through the Wasmtime C API, and renders the frame submitted
 * via `hn:os/frame.present` to PNG (libpng) or PPM (headless) or to a native
 * macOS window (`--window`, backend in hn_window_macos.c).
 *
 * ABI implemented (engine/README.md "hn:os ABI v0.2" + docs/phase0-host-spike.md):
 *   hn:os/app   page(out_ptr, out_cap) -> i32
 *   hn:os/app   asset(name_ptr, name_len, out_ptr, out_cap) -> i32
 *   hn:os/app   width() -> i32
 *   hn:os/app   height() -> i32
 *   hn:os/app   interactive() -> i32
 *   hn:os/diag  log(ptr, len) -> ()
 *   hn:os/frame present(width, height, rgba_ptr, rgba_len) -> i32
 *   hn:os/time  now_ms() -> i64
 *   hn:os/event poll(timeout_ms) -> i32
 *   hn:os/window open/set_title/set_click_through/cursor/close
 *   hn:os/event next(out_ptr, out_cap, timeout_ms) -> i32
 *
 * M1 interactive mode (`--window` and/or `--events`):
 *   - `app.interactive()` = 1; window.open() creates the native window (or
 *     returns -1 when no window capability: `--events` headless).
 *   - `event.next` merges synthetic script events (due on a relative
 *     timeline) with real window events (host queue, 256 entries) and returns
 *     -1 on window close / script end / `--frames` reached / hard budget.
 *   - `--out` writes the last accepted frame on exit; headless one-frame and
 *     `--bench` semantics are unchanged when neither flag is given.
 *
 * Build: see host/build.sh (C host) or host/moonbit/ (MoonBit native entry).
 * This file can also be included by a C shim with -DHN_HOST_NO_MAIN.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <libgen.h>
#include <png.h>
#include <wasmtime.h>
#include <wasi.h>

#include "hn_window.h"
#include "hn_text.h"

#ifdef __APPLE__
#include <crt_externs.h>
#include <mach-o/dyld.h>
#endif

#define HN_DEFAULT_WIDTH 960
#define HN_DEFAULT_HEIGHT 600
#define HN_DEFAULT_FRAMES 1
#define HN_DEFAULT_TIMEOUT_MS 15000
#define HN_MAX_FRAME_DIM 8192
#define HN_MAX_ASSET_BYTES (64u * 1024u * 1024u)
#define HN_MAX_ASSET_NAME 4096
#define HN_MAX_LOG_BYTES (1024u * 1024u)

/* Return codes of the hn:os functions (negative = error). */
#define HN_OK 0
#define HN_ERR_NOT_FOUND (-1)
#define HN_ERR_DENIED (-2)
#define HN_ERR_IO (-3)
#define HN_ERR_BAD_BUF (-4)
#define HN_ERR_FRAME_SIZE (-5)
#define HN_ERR_VIEWPORT (-6)
#define HN_ERR_OOM (-7)
#define HN_ERR_TIMEOUT (-8)

#define HN_WASM_REL_PATH "engine/_build/wasm/release/build/cmd/engine/engine.wasm"

/* --events script timeline items. */
#define HN_SCRIPT_EVENT 0
#define HN_SCRIPT_EXIT 1
#define HN_SCRIPT_MAX_BYTES (4u * 1024u * 1024u)

typedef struct {
  int type; /* HN_SCRIPT_EVENT / HN_SCRIPT_EXIT */
  int64_t due_ms;
  hn_event_t ev;
} hn_script_item_t;

typedef struct {
  hn_script_item_t *items;
  size_t count;
  size_t cap;
  size_t next;
  int64_t due_acc;
  int64_t start_ms; /* elapsed_ms at the first event.next / poll call */
  bool active;
  bool started;
  bool exited;
} hn_script_t;

typedef struct {
  hn_event_t ev[HN_EVENT_QUEUE_CAP];
  int head;
  int count;
  uint64_t dropped;
} hn_event_queue_t;

typedef struct {
  /* options */
  const char *wasm_path;
  const char *page_path;
  const char *html;
  const char *app_root;
  const char *out_path;
  const char *events_path;
  uint8_t *sidecar;
  size_t sidecar_len;
  bool sidecar_loaded;
  bool bench;
  bool headless;
  bool verbose;
  bool window_mode;  /* --window: native window capability */
  bool interactive;  /* --window || --events */
  bool frames_limited;
  int32_t width;
  int32_t height;
  int32_t frames;
  int64_t timeout_ms;

  /* page bytes served by hn:os/app.page */
  uint8_t *page;
  size_t page_len;
  uint64_t page_fnv;

  /* app root (realpath) */
  char app_root_real[PATH_MAX];
  bool have_app_root;

  /* last accepted frame */
  uint8_t *frame;
  size_t frame_cap;
  size_t frame_len;
  int32_t frame_w;
  int32_t frame_h;
  uint64_t frame_fnv;
  int frame_count;
  int last_present_rc;
  int present_errors;

  /* host-side call counters (evidence in --bench) */
  int page_calls;
  int asset_calls;
  int width_calls;
  int height_calls;
  int log_calls;
  uint64_t log_bytes;
  int present_calls;
  int poll_calls;
  bool timeout_hit;

  /* M1 interactive state */
  hn_script_t script;
  hn_event_queue_t evq;
  bool win_open;
  bool win_close_requested;
  bool exit_requested;
  int win_open_calls;
  int win_present_calls;
  int win_present_errors;
  int next_calls;
  int next_events;
  int next_exits;
  int next_timeouts;
  int script_events;
  int win_events;

  /* timings */
  int64_t t_start_ns;
  double wasm_read_ms;
  double wasm_compile_ms;
  double instantiate_ms;
  double run_ms;
  double image_ms;
  double present_copy_ms;
  uint64_t present_bytes_total;
} hn_host_t;

/* ------------------------------------------------------------------------- */
/* small helpers                                                             */

static int64_t now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

static double ns_to_ms(int64_t ns) { return (double)ns / 1e6; }

static int64_t elapsed_ms(const hn_host_t *st) {
  return (now_ns() - st->t_start_ns) / 1000000LL;
}

static uint64_t fnv1a64(const uint8_t *data, size_t len) {
  uint64_t h = 14695981039346656037ULL;
  for (size_t i = 0; i < len; i++) {
    h ^= (uint64_t)data[i];
    h *= 1099511628211ULL;
  }
  return h;
}

static void sleep_ms(int64_t ms) {
  if (ms <= 0) return;
  struct timespec ts;
  ts.tv_sec = (time_t)(ms / 1000);
  ts.tv_nsec = (long)((ms % 1000) * 1000000LL);
  nanosleep(&ts, NULL);
}

static bool read_entire_file(const char *path, uint8_t **out, size_t *out_len,
                             char *err, size_t err_sz) {
  FILE *f = fopen(path, "rb");
  if (!f) {
    snprintf(err, err_sz, "open %s: %s", path, strerror(errno));
    return false;
  }
  struct stat sb;
  if (fstat(fileno(f), &sb) != 0) {
    snprintf(err, err_sz, "stat %s: %s", path, strerror(errno));
    fclose(f);
    return false;
  }
  if (sb.st_size < 0 || (uint64_t)sb.st_size > (uint64_t)256 * 1024 * 1024) {
    snprintf(err, err_sz, "%s: file too large (%lld bytes)", path,
             (long long)sb.st_size);
    fclose(f);
    return false;
  }
  size_t len = (size_t)sb.st_size;
  uint8_t *buf = malloc(len ? len : 1);
  if (!buf) {
    snprintf(err, err_sz, "out of memory reading %s", path);
    fclose(f);
    return false;
  }
  if (len > 0 && fread(buf, 1, len, f) != len) {
    snprintf(err, err_sz, "read %s: %s", path, strerror(errno));
    free(buf);
    fclose(f);
    return false;
  }
  fclose(f);
  *out = buf;
  *out_len = len;
  return true;
}

static bool get_self_path(char *out, size_t out_sz, size_t *file_size) {
  char exe[PATH_MAX];
#ifdef __APPLE__
  uint32_t sz = (uint32_t)sizeof(exe);
  if (_NSGetExecutablePath(exe, &sz) != 0) return false;
#else
  ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (n <= 0) return false;
  exe[n] = 0;
#endif
  char real[PATH_MAX];
  if (!realpath(exe, real)) return false;
  snprintf(out, out_sz, "%s", real);
  if (file_size) {
    struct stat sb;
    *file_size = (stat(real, &sb) == 0) ? (size_t)sb.st_size : 0;
  }
  return true;
}

static size_t self_size_bytes(void) {
  char path[PATH_MAX];
  size_t sz = 0;
  if (!get_self_path(path, sizeof(path), &sz)) return 0;
  return sz;
}

static size_t rss_kb(void) {
  struct rusage ru;
  if (getrusage(RUSAGE_SELF, &ru) != 0) return 0;
#ifdef __APPLE__
  return (size_t)ru.ru_maxrss / 1024; /* macOS reports bytes */
#else
  return (size_t)ru.ru_maxrss; /* Linux reports KiB */
#endif
}

static bool str_ends_with_ci(const char *s, const char *suffix) {
  size_t ls = strlen(s), lf = strlen(suffix);
  if (lf > ls) return false;
  for (size_t i = 0; i < lf; i++) {
    char a = s[ls - lf + i], b = suffix[i];
    if (a >= 'A' && a <= 'Z') a = (char)(a - 'A' + 'a');
    if (b >= 'A' && b <= 'Z') b = (char)(b - 'A' + 'a');
    if (a != b) return false;
  }
  return true;
}

/* ------------------------------------------------------------------------- */
/* wasmtime error / trap reporting                                           */

static void print_wasmtime_error(wasmtime_error_t *err, const char *where) {
  if (!err) return;
  wasm_byte_vec_t msg;
  wasmtime_error_message(err, &msg);
  fprintf(stderr, "[host] %s failed: %.*s\n", where, (int)msg.size, msg.data);
  wasm_byte_vec_delete(&msg);
  wasmtime_error_delete(err);
}

static void print_trap(wasm_trap_t *trap, const char *where) {
  if (!trap) return;
  wasm_byte_vec_t msg;
  wasm_trap_message(trap, &msg);
  size_t n = msg.size;
  while (n > 0 && msg.data[n - 1] == 0) n--;
  wasmtime_trap_code_t code = 0;
  if (wasmtime_trap_code(trap, &code)) {
    fprintf(stderr, "[host] %s trapped (code=%u): %.*s\n", where,
            (unsigned)code, (int)n, msg.data);
  } else {
    fprintf(stderr, "[host] %s trapped: %.*s\n", where, (int)n, msg.data);
  }
  wasm_byte_vec_delete(&msg);
  wasm_trap_delete(trap);
}

static wasm_trap_t *trap_from_msg(const char *msg) {
  return wasmtime_trap_new(msg, strlen(msg));
}

/* ------------------------------------------------------------------------- */
/* guest memory access                                                       */

static bool caller_memory(wasmtime_caller_t *caller, uint8_t **base,
                          size_t *size) {
  wasmtime_context_t *ctx = wasmtime_caller_context(caller);
  wasmtime_extern_t item;
  if (!wasmtime_caller_export_get(caller, "memory", 6, &item)) return false;
  if (item.kind != WASMTIME_EXTERN_MEMORY) return false;
  *base = wasmtime_memory_data(ctx, &item.of.memory);
  *size = wasmtime_memory_data_size(ctx, &item.of.memory);
  return true;
}

static bool range_ok(size_t mem_size, int32_t ptr, int32_t len) {
  if (ptr < 0 || len < 0) return false;
  uint64_t end = (uint64_t)(uint32_t)ptr + (uint64_t)(uint32_t)len;
  return end <= (uint64_t)mem_size;
}

/* ------------------------------------------------------------------------- */
/* M1: event queue, --events script timeline, window glue, event.next        */

static bool evq_push(hn_host_t *st, const hn_event_t *ev) {
  if (st->evq.count >= HN_EVENT_QUEUE_CAP) {
    st->evq.dropped++;
    return false;
  }
  int tail = (st->evq.head + st->evq.count) % HN_EVENT_QUEUE_CAP;
  st->evq.ev[tail] = *ev;
  st->evq.count++;
  return true;
}

static bool evq_pop(hn_host_t *st, hn_event_t *out) {
  if (st->evq.count <= 0) return false;
  *out = st->evq.ev[st->evq.head];
  st->evq.head = (st->evq.head + 1) % HN_EVENT_QUEUE_CAP;
  st->evq.count--;
  return true;
}

/* Native window backend callbacks (called from hn_window_pump -> Cocoa). */
static void host_window_event(void *ud, const hn_event_t *ev) {
  hn_host_t *st = (hn_host_t *)ud;
  st->win_events++;
  if (!evq_push(st, ev)) {
    fprintf(stderr, "[hn:os] event queue full (%d), dropped kind=%d\n",
            HN_EVENT_QUEUE_CAP, ev->kind);
  }
}

static void host_window_close(void *ud) {
  hn_host_t *st = (hn_host_t *)ud;
  st->win_close_requested = true;
}

/* ---- --events script parsing (engine/README.md CLI format) ---- */

static char *hn_trim(char *s) {
  while (*s == ' ' || *s == '\t' || *s == '\r') s++;
  char *e = s + strlen(s);
  while (e > s && (e[-1] == ' ' || e[-1] == '\t' || e[-1] == '\r')) *--e = 0;
  return s;
}

static bool parse_i64_tok(const char *t, int base, int64_t *out) {
  if (!t || !*t) return false;
  char *end = NULL;
  errno = 0;
  long long v = strtoll(t, &end, base);
  if (errno || !end || *end) return false;
  *out = (int64_t)v;
  return true;
}

static bool parse_f64_tok(const char *t, double *out) {
  if (!t || !*t) return false;
  char *end = NULL;
  errno = 0;
  double v = strtod(t, &end);
  if (errno || !end || *end) return false;
  *out = v;
  return true;
}

static bool parse_mods_tok(const char *t, int32_t *out) {
  int64_t v;
  if (parse_i64_tok(t, 0, &v) && v >= 0 && v <= (HN_MOD_SHIFT | HN_MOD_CTRL | HN_MOD_ALT | HN_MOD_META)) {
    *out = (int32_t)v;
    return true;
  }
  if (strlen(t) >= 64) return false;
  char buf[64];
  snprintf(buf, sizeof(buf), "%s", t);
  int32_t m = 0;
  char *save = NULL;
  for (char *p = strtok_r(buf, "+", &save); p; p = strtok_r(NULL, "+", &save)) {
    if (strcasecmp(p, "shift") == 0) m |= HN_MOD_SHIFT;
    else if (strcasecmp(p, "ctrl") == 0 || strcasecmp(p, "control") == 0) m |= HN_MOD_CTRL;
    else if (strcasecmp(p, "alt") == 0 || strcasecmp(p, "option") == 0) m |= HN_MOD_ALT;
    else if (strcasecmp(p, "meta") == 0 || strcasecmp(p, "cmd") == 0 ||
             strcasecmp(p, "command") == 0) m |= HN_MOD_META;
    else return false;
  }
  *out = m;
  return true;
}

/* Resolve a script key token: hnp_key name, or a single printable ASCII
 * character (key = HNP_KEY_PRINTABLE / HNP_KEY_SPACE with UTF-8 text). */
static bool parse_key_tok(const char *t, int32_t mods, int32_t *key,
                          uint8_t *text, size_t text_cap, int32_t *text_len) {
  static const struct {
    const char *name;
    int32_t key;
  } names[] = {
      {"escape", HNP_KEY_ESCAPE},      {"esc", HNP_KEY_ESCAPE},
      {"return", HNP_KEY_RETURN},      {"enter", HNP_KEY_RETURN},
      {"tab", HNP_KEY_TAB},            {"backspace", HNP_KEY_BACKSPACE},
      {"delete", HNP_KEY_DELETE},      {"del", HNP_KEY_DELETE},
      {"left", HNP_KEY_LEFT},          {"right", HNP_KEY_RIGHT},
      {"up", HNP_KEY_UP},              {"down", HNP_KEY_DOWN},
      {"home", HNP_KEY_HOME},          {"end", HNP_KEY_END},
      {"pageup", HNP_KEY_PAGE_UP},     {"page-up", HNP_KEY_PAGE_UP},
      {"pagedown", HNP_KEY_PAGE_DOWN}, {"page-down", HNP_KEY_PAGE_DOWN},
      {"f1", HNP_KEY_F1},              {"f2", HNP_KEY_F2},
      {"f3", HNP_KEY_F3},              {"f4", HNP_KEY_F4},
      {"f5", HNP_KEY_F5},              {"f6", HNP_KEY_F6},
      {"f7", HNP_KEY_F7},              {"f8", HNP_KEY_F8},
      {"f9", HNP_KEY_F9},              {"f10", HNP_KEY_F10},
      {"f11", HNP_KEY_F11},            {"f12", HNP_KEY_F12},
      {"insert", HNP_KEY_INSERT},      {"menu", HNP_KEY_MENU},
      {"capslock", HNP_KEY_CAPS_LOCK}, {"caps-lock", HNP_KEY_CAPS_LOCK},
      {"numlock", HNP_KEY_NUM_LOCK},   {"scrolllock", HNP_KEY_SCROLL_LOCK},
      {"pause", HNP_KEY_PAUSE},        {"space", HNP_KEY_SPACE},
      {"numpadenter", HNP_KEY_ENTER_NUMPAD},
      {"enter-numpad", HNP_KEY_ENTER_NUMPAD},
  };
  *text_len = 0;
  for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
    if (strcasecmp(t, names[i].name) == 0) {
      *key = names[i].key;
      if (names[i].key == HNP_KEY_SPACE && !(mods & (HN_MOD_CTRL | HN_MOD_META))) {
        text[0] = ' ';
        *text_len = 1;
      }
      return true;
    }
  }
  if (strlen(t) == 1) {
    unsigned char c = (unsigned char)t[0];
    if (c >= 0x21 && c <= 0x7e && text_cap >= 1) {
      *key = HNP_KEY_PRINTABLE;
      if (!(mods & (HN_MOD_CTRL | HN_MOD_META))) {
        text[0] = c;
        *text_len = 1;
      }
      return true;
    }
  }
  return false;
}

static bool script_add(hn_host_t *st, int type, const hn_event_t *ev) {
  hn_script_t *s = &st->script;
  if (s->count == s->cap) {
    size_t ncap = s->cap ? s->cap * 2 : 32;
    hn_script_item_t *ni = realloc(s->items, ncap * sizeof(*ni));
    if (!ni) return false;
    s->items = ni;
    s->cap = ncap;
  }
  hn_script_item_t *it = &s->items[s->count++];
  memset(it, 0, sizeof(*it));
  it->type = type;
  it->due_ms = s->due_acc;
  if (ev) it->ev = *ev;
  return true;
}

static void script_free(hn_script_t *s) {
  free(s->items);
  memset(s, 0, sizeof(*s));
}

/* Parse an --events script into a timeline. Returns false with err set. */
static bool script_parse_file(hn_host_t *st, char *err, size_t err_sz) {
  uint8_t *data = NULL;
  size_t len = 0;
  if (!read_entire_file(st->events_path, &data, &len, err, err_sz)) return false;
  if (len > HN_SCRIPT_MAX_BYTES) {
    snprintf(err, err_sz, "%s: script too large (%zu bytes)", st->events_path, len);
    free(data);
    return false;
  }
  char *text = malloc(len + 1);
  if (!text) {
    snprintf(err, err_sz, "out of memory reading %s", st->events_path);
    free(data);
    return false;
  }
  memcpy(text, data, len);
  text[len] = 0;
  free(data);

  int lineno = 0;
  bool ok = true;
  char *p = text;
  while (p && ok) {
    char *nl = strchr(p, '\n');
    if (nl) *nl = 0;
    char *line = p;
    p = nl ? nl + 1 : NULL;
    lineno++;
    char *hash = strchr(line, '#');
    if (hash) *hash = 0;
    line = hn_trim(line);
    if (!*line) continue;

    char *tok[12];
    int nt = 0;
    char *q = line;
    while (*q) {
      while (*q == ' ' || *q == '\t' || *q == '\r') q++;
      if (!*q) break;
      if (nt >= 12) { nt = 99; break; }
      tok[nt++] = q;
      while (*q && *q != ' ' && *q != '\t' && *q != '\r') q++;
      if (*q) *q++ = 0;
    }
    if (nt == 0) continue;
    hn_event_t ev;
    memset(&ev, 0, sizeof(ev));
    const char *cmd = tok[0];
    char msg[256];
    msg[0] = 0;
    if (strcmp(cmd, "move") == 0) {
      double x, y;
      if (nt != 3 || !parse_f64_tok(tok[1], &x) || !parse_f64_tok(tok[2], &y))
        snprintf(msg, sizeof(msg), "move expects: move <x> <y>");
      else {
        ev.kind = HN_EV_MOVE;
        ev.x = (float)x;
        ev.y = (float)y;
        if (!script_add(st, HN_SCRIPT_EVENT, &ev)) snprintf(msg, sizeof(msg), "out of memory");
      }
    } else if (strcmp(cmd, "down") == 0 || strcmp(cmd, "up") == 0) {
      double x, y;
      if (nt != 3 || !parse_f64_tok(tok[1], &x) || !parse_f64_tok(tok[2], &y))
        snprintf(msg, sizeof(msg), "%s expects: %s <x> <y>", cmd, cmd);
      else {
        ev.kind = cmd[0] == 'd' ? HN_EV_DOWN : HN_EV_UP;
        ev.x = (float)x;
        ev.y = (float)y;
        ev.key = 0; /* left button (ABI: 0=left 1=middle 2=right) */
        if (!script_add(st, HN_SCRIPT_EVENT, &ev)) snprintf(msg, sizeof(msg), "out of memory");
      }
    } else if (strcmp(cmd, "scroll") == 0) {
      double dx, dy, x, y;
      if (nt != 5 || !parse_f64_tok(tok[1], &dx) || !parse_f64_tok(tok[2], &dy) ||
          !parse_f64_tok(tok[3], &x) || !parse_f64_tok(tok[4], &y))
        snprintf(msg, sizeof(msg), "scroll expects: scroll <dx> <dy> <x> <y>");
      else {
        ev.kind = HN_EV_SCROLL;
        ev.dx = (float)dx;
        ev.dy = (float)dy;
        ev.x = (float)x;
        ev.y = (float)y;
        if (!script_add(st, HN_SCRIPT_EVENT, &ev)) snprintf(msg, sizeof(msg), "out of memory");
      }
    } else if (strcmp(cmd, "key") == 0) {
      int32_t mods = 0;
      if (nt < 3 || nt > 4 || (strcmp(tok[1], "down") != 0 && strcmp(tok[1], "up") != 0))
        snprintf(msg, sizeof(msg), "key expects: key down|up <key> [mods]");
      else if (nt == 4 && !parse_mods_tok(tok[3], &mods))
        snprintf(msg, sizeof(msg), "bad key mods \"%s\" (use bits 1=shift 2=ctrl 4=alt 8=meta or names like shift+meta)", tok[3]);
      else {
        int32_t key = 0, tlen = 0;
        if (!parse_key_tok(tok[2], mods, &key, ev.text, sizeof(ev.text), &tlen))
          snprintf(msg, sizeof(msg), "unknown key \"%s\"", tok[2]);
        else {
          ev.kind = strcmp(tok[1], "down") == 0 ? HN_EV_KEY_DOWN : HN_EV_KEY_UP;
          ev.key = key;
          ev.mods = mods;
          ev.text_len = strcmp(tok[1], "down") == 0 ? tlen : 0;
          if (!script_add(st, HN_SCRIPT_EVENT, &ev)) snprintf(msg, sizeof(msg), "out of memory");
        }
      }
    } else if (strcmp(cmd, "wait") == 0) {
      int64_t ms;
      if (nt != 2 || !parse_i64_tok(tok[1], 10, &ms) || ms < 0 || ms > 600000)
        snprintf(msg, sizeof(msg), "wait expects: wait <ms> (0..600000)");
      else
        st->script.due_acc += ms;
    } else if (strcmp(cmd, "close") == 0) {
      if (nt != 1) snprintf(msg, sizeof(msg), "close takes no arguments");
      else if (!script_add(st, HN_SCRIPT_EXIT, NULL)) snprintf(msg, sizeof(msg), "out of memory");
    } else {
      snprintf(msg, sizeof(msg), "unknown command \"%s\"", cmd);
    }
    if (msg[0]) {
      snprintf(err, err_sz, "%s:%d: %s", st->events_path, lineno, msg);
      ok = false;
    }
  }
  free(text);
  if (ok) {
    /* End of script = exit at the final due time (after trailing waits). */
    if (!script_add(st, HN_SCRIPT_EXIT, NULL)) {
      snprintf(err, err_sz, "%s: out of memory", st->events_path);
      ok = false;
    }
  }
  if (!ok) {
    script_free(&st->script);
    return false;
  }
  st->script.active = true;
  fprintf(stderr, "[host] events=%s items=%zu (events + implicit exit)\n",
          st->events_path, st->script.count);
  return true;
}

static void script_ensure_started(hn_host_t *st) {
  if (st->script.active && !st->script.started) {
    st->script.started = true;
    st->script.start_ms = elapsed_ms(st);
  }
}

static int64_t script_now_ms(const hn_host_t *st) {
  return elapsed_ms(st) - st->script.start_ms;
}

static int64_t script_next_due_ms(const hn_host_t *st) {
  if (!st->script.active || st->script.next >= st->script.count) return INT64_MAX;
  return st->script.items[st->script.next].due_ms;
}

/* Push due script events into the queue (stops when queue is full). */
static void script_inject(hn_host_t *st) {
  while (st->script.active && st->script.next < st->script.count) {
    hn_script_item_t *it = &st->script.items[st->script.next];
    if (it->type != HN_SCRIPT_EVENT) break;
    if (it->due_ms > script_now_ms(st)) break;
    if (!evq_push(st, &it->ev)) break;
    st->script.next++;
    st->script_events++;
  }
}

static bool script_exit_due(hn_host_t *st) {
  if (!st->script.active || st->script.next >= st->script.count) return false;
  hn_script_item_t *it = &st->script.items[st->script.next];
  return it->type == HN_SCRIPT_EXIT && it->due_ms <= script_now_ms(st);
}

static void wr_le32(uint8_t *p, uint32_t v) {
  p[0] = (uint8_t)(v & 0xff);
  p[1] = (uint8_t)((v >> 8) & 0xff);
  p[2] = (uint8_t)((v >> 16) & 0xff);
  p[3] = (uint8_t)((v >> 24) & 0xff);
}

/* 32B header (little endian) + text; truncates text to out_cap and writes the
 * actual text_len back into the header. Returns bytes written or -2. */
static int32_t serialize_event(const hn_event_t *ev, uint8_t *out, int32_t out_cap) {
  if (out_cap < 32) return -2;
  int32_t tlen = ev->text_len;
  if (tlen < 0) tlen = 0;
  if (tlen > HN_EVENT_TEXT_MAX) tlen = HN_EVENT_TEXT_MAX;
  int32_t max_text = out_cap - 32;
  int32_t copy = tlen < max_text ? tlen : max_text;
  uint32_t u;
  wr_le32(out + 0, (uint32_t)ev->kind);
  memcpy(&u, &ev->x, 4);
  wr_le32(out + 4, u);
  memcpy(&u, &ev->y, 4);
  wr_le32(out + 8, u);
  memcpy(&u, &ev->dx, 4);
  wr_le32(out + 12, u);
  memcpy(&u, &ev->dy, 4);
  wr_le32(out + 16, u);
  wr_le32(out + 20, (uint32_t)ev->key);
  wr_le32(out + 24, (uint32_t)ev->mods);
  wr_le32(out + 28, (uint32_t)copy);
  if (copy > 0) memcpy(out + 32, ev->text, (size_t)copy);
  return 32 + copy;
}

/* Blocking/merging implementation of hn:os/event.next. */
static int32_t host_event_next(hn_host_t *st, uint8_t *out, int32_t out_cap,
                               int32_t timeout_ms) {
  int64_t entry = elapsed_ms(st);
  int64_t deadline = timeout_ms >= 0 ? entry + (int64_t)timeout_ms : INT64_MAX;
  script_ensure_started(st);
  for (;;) {
    int64_t now = elapsed_ms(st);
    if (st->timeout_ms > 0 && now >= st->timeout_ms) {
      if (!st->timeout_hit) {
        st->timeout_hit = true;
        fprintf(stderr,
                "[hn:os] event.next: wall-clock budget %lld ms exceeded\n",
                (long long)st->timeout_ms);
      }
      st->next_exits++;
      return -1;
    }
    if (st->frames_limited && st->frame_count >= st->frames) {
      st->next_exits++;
      return -1;
    }
    if (st->script.active && !st->script.exited) script_inject(st);
    hn_event_t ev;
    if (evq_pop(st, &ev)) {
      int32_t n = serialize_event(&ev, out, out_cap);
      if (n < 0) return -2;
      if (st->verbose) {
        fprintf(stderr,
                "[hn:os] event.next -> kind=%d x=%.1f y=%.1f dx=%.1f dy=%.1f "
                "key=%d mods=%d text_len=%d\n",
                ev.kind, (double)ev.x, (double)ev.y, (double)ev.dx,
                (double)ev.dy, ev.key, ev.mods, ev.text_len);
      }
      st->next_events++;
      return n;
    }
    if (st->exit_requested) {
      st->next_exits++;
      return -1;
    }
    if (st->script.active) {
      if (st->script.exited) {
        st->next_exits++;
        return -1;
      }
      if (script_exit_due(st)) {
        st->script.exited = true;
        st->next_exits++;
        return -1;
      }
    }
    if (st->win_close_requested) {
      st->next_exits++;
      return -1;
    }
    if (now >= deadline) {
      st->next_timeouts++;
      return 0;
    }
    int64_t wait = deadline == INT64_MAX ? 1000 : deadline - now;
    if (st->timeout_ms > 0) {
      int64_t b = st->timeout_ms - now;
      if (b < wait) wait = b;
    }
    if (st->script.active && !st->script.exited) {
      int64_t due = script_next_due_ms(st) - script_now_ms(st);
      if (due < wait) wait = due;
    }
    if (wait < 0) wait = 0;
    if (wait > 1000) wait = 1000;
    if (st->win_open) {
      if (hn_window_pump((int)wait) > 0) continue;
    } else if (wait > 0) {
      sleep_ms(wait);
    }
  }
}

/* ------------------------------------------------------------------------- */
/* hn:os/app callbacks                                                       */

static wasm_trap_t *cb_app_page(void *env, wasmtime_caller_t *caller,
                                const wasmtime_val_t *args, size_t nargs,
                                wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t out_ptr = args[0].of.i32;
  int32_t out_cap = args[1].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/app.page: guest memory export not found");
  st->page_calls++;
  if (out_cap < 0 || out_ptr < 0 ||
      (out_cap > 0 && !range_ok(mem_size, out_ptr, out_cap))) {
    fprintf(stderr,
            "[hn:os] app.page: bad guest buffer ptr=%d cap=%d (mem=%zu)\n",
            out_ptr, out_cap, mem_size);
    results[0].kind = WASMTIME_I32;
    results[0].of.i32 = HN_ERR_BAD_BUF;
    return NULL;
  }
  size_t copy_len =
      st->page_len < (size_t)out_cap ? st->page_len : (size_t)out_cap;
  if (copy_len > 0) memcpy(base + (size_t)out_ptr, st->page, copy_len);
  if (st->page_len > (size_t)INT32_MAX) {
    fprintf(stderr, "[hn:os] app.page: page too large (%zu bytes)\n",
            st->page_len);
    results[0].kind = WASMTIME_I32;
    results[0].of.i32 = HN_ERR_IO;
    return NULL;
  }
  if (st->verbose) {
    fprintf(stderr,
            "[hn:os] app.page(out=%d, cap=%d) -> len=%zu (copied %zu)\n",
            out_ptr, out_cap, st->page_len, copy_len);
  }
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = (int32_t)st->page_len;
  return NULL;
}

/* Resolve an asset name relative to the app root. Returns 0 or a negative
 * HN_ERR_* code. Rejects absolute paths, any ".." component, and symlinks that
 * escape the app root; the final target must be a regular file. */
static int resolve_asset(hn_host_t *st, const char *name, char *resolved,
                         size_t resolved_sz) {
  if (!st->have_app_root) return HN_ERR_DENIED;
  size_t nl = strlen(name);
  if (nl == 0 || nl > HN_MAX_ASSET_NAME) return HN_ERR_DENIED;
  if (name[0] == '/') return HN_ERR_DENIED;
  for (const char *p = name; *p;) {
    const char *seg = p;
    while (*p && *p != '/') p++;
    size_t n = (size_t)(p - seg);
    if (n == 2 && seg[0] == '.' && seg[1] == '.') return HN_ERR_DENIED;
    if (*p == '/') p++;
  }
  int n = snprintf(resolved, resolved_sz, "%s/%s", st->app_root_real, name);
  if (n < 0 || (size_t)n >= resolved_sz) return HN_ERR_DENIED;
  char real[PATH_MAX];
  if (!realpath(resolved, real)) {
    if (errno == ENOENT || errno == ENOTDIR) return HN_ERR_NOT_FOUND;
    return HN_ERR_IO;
  }
  size_t root_len = strlen(st->app_root_real);
  if (strncmp(real, st->app_root_real, root_len) != 0) return HN_ERR_DENIED;
  if (real[root_len] != '\0' && real[root_len] != '/') return HN_ERR_DENIED;
  struct stat sb;
  if (stat(real, &sb) != 0)
    return (errno == ENOENT) ? HN_ERR_NOT_FOUND : HN_ERR_IO;
  if (!S_ISREG(sb.st_mode)) return HN_ERR_IO;
  if ((uint64_t)sb.st_size > HN_MAX_ASSET_BYTES) return HN_ERR_IO;
  if (strlen(real) >= resolved_sz) return HN_ERR_DENIED;
  strcpy(resolved, real);
  return HN_OK;
}

static wasm_trap_t *cb_app_asset(void *env, wasmtime_caller_t *caller,
                                 const wasmtime_val_t *args, size_t nargs,
                                 wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t name_ptr = args[0].of.i32;
  int32_t name_len = args[1].of.i32;
  int32_t out_ptr = args[2].of.i32;
  int32_t out_cap = args[3].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/app.asset: guest memory export not found");
  st->asset_calls++;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_ERR_BAD_BUF;
  if (name_len <= 0 || name_len > HN_MAX_ASSET_NAME ||
      !range_ok(mem_size, name_ptr, name_len)) {
    fprintf(stderr, "[hn:os] app.asset: bad name buffer ptr=%d len=%d\n",
            name_ptr, name_len);
    return NULL;
  }
  char name[HN_MAX_ASSET_NAME + 1];
  memcpy(name, base + (size_t)name_ptr, (size_t)name_len);
  name[name_len] = '\0';
  if (memchr(name, '\0', (size_t)name_len) != NULL) {
    fprintf(stderr, "[hn:os] app.asset: name contains NUL\n");
    results[0].of.i32 = HN_ERR_DENIED;
    return NULL;
  }
  char resolved[PATH_MAX];
  int rc = resolve_asset(st, name, resolved, sizeof(resolved));
  if (rc != HN_OK) {
    fprintf(stderr, "[hn:os] app.asset(\"%s\") -> %s (%d)\n", name,
            rc == HN_ERR_NOT_FOUND   ? "not found"
            : rc == HN_ERR_DENIED    ? "denied"
                                     : "io error",
            rc);
    results[0].of.i32 = rc;
    return NULL;
  }
  if (out_cap < 0 || out_ptr < 0 ||
      (out_cap > 0 && !range_ok(mem_size, out_ptr, out_cap))) {
    fprintf(stderr,
            "[hn:os] app.asset(\"%s\"): bad guest buffer ptr=%d cap=%d\n", name,
            out_ptr, out_cap);
    results[0].of.i32 = HN_ERR_BAD_BUF;
    return NULL;
  }
  uint8_t *data = NULL;
  size_t len = 0;
  char err[256];
  if (!read_entire_file(resolved, &data, &len, err, sizeof(err))) {
    fprintf(stderr, "[hn:os] app.asset(\"%s\"): %s\n", name, err);
    results[0].of.i32 = HN_ERR_IO;
    return NULL;
  }
  if (len > (size_t)INT32_MAX) {
    fprintf(stderr, "[hn:os] app.asset(\"%s\"): too large (%zu bytes)\n", name,
            len);
    free(data);
    results[0].of.i32 = HN_ERR_IO;
    return NULL;
  }
  size_t copy_len = len < (size_t)out_cap ? len : (size_t)out_cap;
  if (copy_len > 0) memcpy(base + (size_t)out_ptr, data, copy_len);
  if (st->verbose) {
    fprintf(stderr,
            "[hn:os] app.asset(\"%s\") -> %s (%zu bytes, copied %zu, fnv=0x%016llx)\n",
            name, resolved, len, copy_len,
            (unsigned long long)fnv1a64(data, len));
  }
  free(data);
  results[0].of.i32 = (int32_t)len;
  return NULL;
}

static wasm_trap_t *cb_app_width(void *env, wasmtime_caller_t *caller,
                                 const wasmtime_val_t *args, size_t nargs,
                                 wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)args;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  st->width_calls++;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = st->width;
  return NULL;
}

static wasm_trap_t *cb_app_height(void *env, wasmtime_caller_t *caller,
                                  const wasmtime_val_t *args, size_t nargs,
                                  wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)args;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  st->height_calls++;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = st->height;
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* hn:os/diag.log                                                            */

static wasm_trap_t *cb_diag_log(void *env, wasmtime_caller_t *caller,
                                const wasmtime_val_t *args, size_t nargs,
                                wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)results;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t ptr = args[0].of.i32;
  int32_t len = args[1].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/diag.log: guest memory export not found");
  if (len < 0 || !range_ok(mem_size, ptr, len))
    return trap_from_msg("hn:os/diag.log: bad guest buffer");
  size_t n = (size_t)len;
  if (n > HN_MAX_LOG_BYTES) n = HN_MAX_LOG_BYTES;
  fwrite("[guest] ", 1, 8, stderr);
  if (n > 0) fwrite(base + (size_t)ptr, 1, n, stderr);
  if (n == 0 || base[(size_t)ptr + n - 1] != '\n') fputc('\n', stderr);
  fflush(stderr);
  st->log_calls++;
  st->log_bytes += n;
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* hn:os/frame.present                                                       */

static wasm_trap_t *cb_frame_present(void *env, wasmtime_caller_t *caller,
                                     const wasmtime_val_t *args, size_t nargs,
                                     wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t w = args[0].of.i32;
  int32_t h = args[1].of.i32;
  int32_t ptr = args[2].of.i32;
  int32_t len = args[3].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  int64_t t0 = now_ns();
  st->present_calls++;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_ERR_FRAME_SIZE;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/frame.present: guest memory export not found");
  if (w <= 0 || h <= 0 || w > HN_MAX_FRAME_DIM || h > HN_MAX_FRAME_DIM) {
    fprintf(stderr, "[hn:os] frame.present: bad dimensions %dx%d\n", w, h);
    goto done;
  }
  uint64_t need = (uint64_t)(uint32_t)w * (uint64_t)(uint32_t)h * 4ULL;
  if (need > (uint64_t)SIZE_MAX || (uint64_t)(uint32_t)len != need) {
    fprintf(stderr,
            "[hn:os] frame.present: rgba_len mismatch for %dx%d: got %d, "
            "want %llu\n",
            w, h, len, (unsigned long long)need);
    goto done;
  }
  if (ptr < 0 || !range_ok(mem_size, ptr, len)) {
    fprintf(stderr,
            "[hn:os] frame.present: bad guest buffer ptr=%d len=%d (mem=%zu)\n",
            ptr, len, mem_size);
    results[0].of.i32 = HN_ERR_BAD_BUF;
    goto done;
  }
  if (w != st->width || h != st->height) {
    fprintf(stderr,
            "[hn:os] frame.present: frame %dx%d does not match viewport %dx%d "
            "(--width/--height)\n",
            w, h, st->width, st->height);
    results[0].of.i32 = HN_ERR_VIEWPORT;
    goto done;
  }
  if (st->timeout_ms > 0 && st->frame_count > 0 &&
      elapsed_ms(st) >= st->timeout_ms) {
    st->timeout_hit = true;
    fprintf(stderr,
            "[hn:os] frame.present: wall-clock budget %lld ms exceeded\n",
            (long long)st->timeout_ms);
    results[0].of.i32 = HN_ERR_TIMEOUT;
    goto done;
  }
  if (need > st->frame_cap) {
    uint8_t *nf = realloc(st->frame, (size_t)need);
    if (!nf) {
      fprintf(stderr, "[hn:os] frame.present: out of memory (%llu bytes)\n",
              (unsigned long long)need);
      results[0].of.i32 = HN_ERR_OOM;
      goto done;
    }
    st->frame = nf;
    st->frame_cap = (size_t)need;
  }
  memcpy(st->frame, base + (size_t)ptr, (size_t)need);
  st->frame_w = w;
  st->frame_h = h;
  st->frame_len = (size_t)need;
  st->frame_fnv = fnv1a64(st->frame, (size_t)need);
  st->frame_count++;
  st->present_copy_ms += ns_to_ms(now_ns() - t0);
  st->present_bytes_total += need;
  if (st->win_open) {
    st->win_present_calls++;
    int wr = hn_window_present(w, h, st->frame);
    if (wr != 0) {
      st->win_present_errors++;
      fprintf(stderr, "[hn:os] frame.present: window present failed\n");
      results[0].of.i32 = HN_ERR_IO;
      st->last_present_rc = HN_ERR_IO;
      st->present_errors++;
      return NULL;
    }
  }
  fprintf(stderr,
          "[hn:os] frame.present #%d: %dx%d rgba=%llu bytes fnv=0x%016llx -> "
          "accepted\n",
          st->frame_count, w, h, (unsigned long long)need,
          (unsigned long long)st->frame_fnv);
  results[0].of.i32 = HN_OK;
  return NULL;

done:
  st->last_present_rc = results[0].of.i32;
  st->present_errors++;
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* hn:os/time.now_ms                                                         */

static wasm_trap_t *cb_time_now_ms(void *env, wasmtime_caller_t *caller,
                                   const wasmtime_val_t *args, size_t nargs,
                                   wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)args;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  results[0].kind = WASMTIME_I64;
  results[0].of.i64 = elapsed_ms(st);
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* hn:os/event.poll                                                          */

static wasm_trap_t *cb_event_poll(void *env, wasmtime_caller_t *caller,
                                  const wasmtime_val_t *args, size_t nargs,
                                  wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t timeout = args[0].of.i32;
  st->poll_calls++;
  results[0].kind = WASMTIME_I32;
  if (st->frames_limited && st->frame_count >= st->frames) {
    results[0].of.i32 = 1; /* close/quit: enough frames presented */
    return NULL;
  }
  if (st->timeout_ms > 0 && elapsed_ms(st) >= st->timeout_ms) {
    st->timeout_hit = true;
    fprintf(stderr, "[hn:os] event.poll: wall-clock budget %lld ms exceeded\n",
            (long long)st->timeout_ms);
    results[0].of.i32 = 1;
    return NULL;
  }
  if (st->interactive) {
    script_ensure_started(st);
    if (st->exit_requested || st->win_close_requested || st->script.exited ||
        script_exit_due(st)) {
      results[0].of.i32 = 1;
      return NULL;
    }
    int64_t wait = timeout > 0 ? timeout : 0;
    if (wait > 1000) wait = 1000;
    if (st->timeout_ms > 0) {
      int64_t remain = st->timeout_ms - elapsed_ms(st);
      if (remain < wait) wait = remain > 0 ? remain : 0;
    }
    if (wait > 0) {
      if (st->win_open)
        hn_window_pump((int)wait);
      else
        sleep_ms(wait);
    }
    if (st->exit_requested || st->win_close_requested || st->script.exited ||
        script_exit_due(st)) {
      results[0].of.i32 = 1;
      return NULL;
    }
    results[0].of.i32 = 0;
    return NULL;
  }
  /* Headless: no input events; honor a small bounded timeout so a guest that
   * polls with timeout does not spin and the host clock still advances. */
  if (timeout > 0) {
    int64_t wait = timeout;
    if (wait > 1000) wait = 1000;
    if (st->timeout_ms > 0) {
      int64_t remain = st->timeout_ms - elapsed_ms(st);
      if (remain < wait) wait = remain > 0 ? remain : 0;
    }
    sleep_ms(wait);
  }
  results[0].of.i32 = 0;
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* M1: app.interactive, window.*, event.next callbacks                       */

static wasm_trap_t *cb_app_interactive(void *env, wasmtime_caller_t *caller,
                                       const wasmtime_val_t *args, size_t nargs,
                                       wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)args;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = st->interactive ? 1 : 0;
  return NULL;
}

static wasm_trap_t *cb_window_open(void *env, wasmtime_caller_t *caller,
                                   const wasmtime_val_t *args, size_t nargs,
                                   wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = -1;
  st->win_open_calls++;
  if (!st->window_mode) {
    return NULL;
  }
  if (st->win_open || st->exit_requested) {
    fprintf(stderr, "[hn:os] window.open: window already open/closed\n");
    results[0].of.i32 = -2;
    return NULL;
  }
  uint8_t *base = NULL;
  size_t mem_size = 0;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/window.open: guest memory export not found");
  int32_t title_ptr = args[0].of.i32;
  int32_t title_len = args[1].of.i32;
  int32_t w = args[2].of.i32;
  int32_t h = args[3].of.i32;
  int32_t flags = args[4].of.i32;
  int32_t x = args[5].of.i32;
  int32_t y = args[6].of.i32;
  if (title_len < 0 || title_len > 4096 || title_ptr < 0 ||
      (title_len > 0 && !range_ok(mem_size, title_ptr, title_len))) {
    fprintf(stderr, "[hn:os] window.open: bad title ptr=%d len=%d\n",
            title_ptr, title_len);
    results[0].of.i32 = -2;
    return NULL;
  }
  char title[4097];
  if (title_len > 0) memcpy(title, base + (size_t)title_ptr, (size_t)title_len);
  title[title_len] = 0;
  if (w <= 0 || h <= 0 || w > HN_MAX_FRAME_DIM || h > HN_MAX_FRAME_DIM) {
    fprintf(stderr, "[hn:os] window.open: bad size %dx%d\n", w, h);
    results[0].of.i32 = -2;
    return NULL;
  }
  int32_t out_w = w, out_h = h;
  char w_err[256];
  w_err[0] = 0;
  int rc = hn_window_open(title, w, h, flags, x, y, host_window_event,
                          host_window_close, st, &out_w, &out_h, w_err,
                          sizeof(w_err));
  if (rc == 0) {
    st->win_open = true;
    if (out_w > 0 && out_h > 0) {
      st->width = out_w;
      st->height = out_h;
    }
    fprintf(stderr, "[hn:os] window.open: %dx%d flags=0x%x title=\"%s\"\n",
            st->width, st->height, (unsigned)flags, title);
  } else {
    fprintf(stderr, "[hn:os] window.open: %s%s\n",
            rc == -1 ? "unsupported (headless)" : "failed",
            w_err[0] ? w_err : "");
    if (!st->script.active) st->exit_requested = true;
  }
  results[0].of.i32 = rc;
  return NULL;
}

static bool read_guest_string(wasmtime_caller_t *caller, int32_t ptr,
                              int32_t len, char *out, size_t out_cap,
                              const char *where) {
  uint8_t *base = NULL;
  size_t mem_size = 0;
  if (!caller_memory(caller, &base, &mem_size)) {
    fprintf(stderr, "[hn:os] %s: guest memory export not found\n", where);
    return false;
  }
  if (len < 0 || len > (int32_t)out_cap - 1 || ptr < 0 ||
      (len > 0 && !range_ok(mem_size, ptr, len))) {
    fprintf(stderr, "[hn:os] %s: bad buffer ptr=%d len=%d\n", where, ptr, len);
    return false;
  }
  if (len > 0) memcpy(out, base + (size_t)ptr, (size_t)len);
  out[len] = 0;
  return true;
}

static wasm_trap_t *cb_window_set_title(void *env, wasmtime_caller_t *caller,
                                        const wasmtime_val_t *args, size_t nargs,
                                        wasmtime_val_t *results, size_t nresults) {
  (void)env;
  (void)nargs;
  (void)results;
  (void)nresults;
  char title[4097];
  if (!read_guest_string(caller, args[0].of.i32, args[1].of.i32, title,
                         sizeof(title), "window.set_title"))
    return NULL;
  hn_window_set_title(title);
  return NULL;
}

static wasm_trap_t *cb_window_set_click_through(void *env,
                                                wasmtime_caller_t *caller,
                                                const wasmtime_val_t *args,
                                                size_t nargs,
                                                wasmtime_val_t *results,
                                                size_t nresults) {
  (void)env;
  (void)caller;
  (void)nargs;
  (void)results;
  (void)nresults;
  hn_window_set_click_through(args[0].of.i32 != 0);
  return NULL;
}

static wasm_trap_t *cb_window_cursor(void *env, wasmtime_caller_t *caller,
                                     const wasmtime_val_t *args, size_t nargs,
                                     wasmtime_val_t *results, size_t nresults) {
  (void)env;
  (void)caller;
  (void)nargs;
  (void)results;
  (void)nresults;
  hn_window_set_cursor(args[0].of.i32);
  return NULL;
}

static wasm_trap_t *cb_window_close(void *env, wasmtime_caller_t *caller,
                                    const wasmtime_val_t *args, size_t nargs,
                                    wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)args;
  (void)nargs;
  (void)results;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  if (st->win_open) {
    hn_window_close();
    st->win_open = false;
  }
  st->exit_requested = true;
  return NULL;
}

static wasm_trap_t *cb_event_next(void *env, wasmtime_caller_t *caller,
                                  const wasmtime_val_t *args, size_t nargs,
                                  wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = -2;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/event.next: guest memory export not found");
  int32_t out_ptr = args[0].of.i32;
  int32_t out_cap = args[1].of.i32;
  int32_t timeout = args[2].of.i32;
  if (out_cap < 32 || out_ptr < 0 || !range_ok(mem_size, out_ptr, out_cap)) {
    fprintf(stderr, "[hn:os] event.next: bad buffer ptr=%d cap=%d\n", out_ptr,
            out_cap);
    return NULL;
  }
  st->next_calls++;
  int32_t n = host_event_next(st, base + (size_t)out_ptr, out_cap, timeout);
  results[0].of.i32 = n;
  if (n < 0 && n != -1) fprintf(stderr, "[hn:os] event.next: error %d\n", n);
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* M2: app.sidecar_css + hn:os/text callbacks                                */

static wasm_trap_t *cb_app_sidecar_css(void *env, wasmtime_caller_t *caller,
                                       const wasmtime_val_t *args, size_t nargs,
                                       wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t out_ptr = args[0].of.i32;
  int32_t out_cap = args[1].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_ERR_NOT_FOUND;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/app.sidecar_css: guest memory export not found");
  if (out_cap < 0 || out_ptr < 0 ||
      (out_cap > 0 && !range_ok(mem_size, out_ptr, out_cap))) {
    results[0].of.i32 = HN_ERR_BAD_BUF;
    return NULL;
  }
  if (!st->sidecar_loaded) {
    st->sidecar_loaded = true;
    if (st->page_path) {
      char css_path[PATH_MAX];
      snprintf(css_path, sizeof(css_path), "%s", st->page_path);
      char *slash = strrchr(css_path, '/');
      char *dot = strrchr(slash ? slash + 1 : css_path, '.');
      if (dot) {
        *dot = 0;
        snprintf(css_path, sizeof(css_path), "%s.css", css_path);
      } else {
        snprintf(css_path, sizeof(css_path), "%s.css", st->page_path);
      }
      uint8_t *data = NULL;
      size_t len = 0;
      char err2[256];
      if (read_entire_file(css_path, &data, &len, err2, sizeof(err2))) {
        st->sidecar = data;
        st->sidecar_len = len;
      }
    }
  }
  if (!st->sidecar) {
    results[0].of.i32 = HN_ERR_NOT_FOUND;
    return NULL;
  }
  size_t copy_len =
      st->sidecar_len < (size_t)out_cap ? st->sidecar_len : (size_t)out_cap;
  if (copy_len > 0) memcpy(base + (size_t)out_ptr, st->sidecar, copy_len);
  results[0].of.i32 = (int32_t)st->sidecar_len;
  return NULL;
}

static wasm_trap_t *cb_text_available(void *env, wasmtime_caller_t *caller,
                                      const wasmtime_val_t *args, size_t nargs,
                                      wasmtime_val_t *results, size_t nresults) {
  (void)env;
  (void)caller;
  (void)args;
  (void)nargs;
  (void)nresults;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = hn_text_available() ? 1 : 0;
  return NULL;
}

static wasm_trap_t *cb_text_shape(void *env, wasmtime_caller_t *caller,
                                  const wasmtime_val_t *args, size_t nargs,
                                  wasmtime_val_t *results, size_t nresults) {
  (void)env;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/text.shape: guest memory export not found");
  int32_t tptr = args[0].of.i32, tlen = args[1].of.i32;
  int32_t fptr = args[2].of.i32, flen = args[3].of.i32;
  int32_t size_q8 = args[4].of.i32, weight = args[5].of.i32;
  int32_t italic = args[6].of.i32;
  int32_t optr = args[7].of.i32, ocap = args[8].of.i32;
  if (tlen < 0 || fptr < 0 || flen < 0 || ocap < 0 || optr < 0 ||
      (tlen > 0 && !range_ok(mem_size, tptr, tlen)) ||
      (flen > 0 && !range_ok(mem_size, fptr, flen)) ||
      (ocap > 0 && !range_ok(mem_size, optr, ocap))) {
    results[0].of.i32 = HN_ERR_BAD_BUF;
    return NULL;
  }
  results[0].of.i32 = hn_text_shape(
      tlen > 0 ? base + (size_t)tptr : NULL, tlen,
      flen > 0 ? base + (size_t)fptr : NULL, flen, size_q8, weight, italic,
      base + (size_t)optr, ocap);
  return NULL;
}

static wasm_trap_t *cb_text_raster_glyph(void *env, wasmtime_caller_t *caller,
                                         const wasmtime_val_t *args,
                                         size_t nargs,
                                         wasmtime_val_t *results,
                                         size_t nresults) {
  (void)env;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/text.raster_glyph: guest memory export not found");
  int32_t font_id = args[0].of.i32, glyph_id = args[1].of.i32;
  int32_t size_q8 = args[2].of.i32;
  int32_t optr = args[3].of.i32, ocap = args[4].of.i32;
  if (ocap < 0 || optr < 0 || (ocap > 0 && !range_ok(mem_size, optr, ocap))) {
    results[0].of.i32 = HN_ERR_BAD_BUF;
    return NULL;
  }
  results[0].of.i32 = hn_text_raster_glyph(font_id, glyph_id, size_q8,
                                           base + (size_t)optr, ocap);
  (void)st;
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* image output                                                              */

static bool write_png(const char *path, int32_t w, int32_t h,
                      const uint8_t *rgba, char *err, size_t err_sz) {
  png_image image;
  memset(&image, 0, sizeof(image));
  image.version = PNG_IMAGE_VERSION;
  image.width = (png_uint_32)w;
  image.height = (png_uint_32)h;
  image.format = PNG_FORMAT_RGBA;
  if (!png_image_write_to_file(&image, path, 0, rgba, 0, NULL)) {
    snprintf(err, err_sz, "libpng: %s",
             image.message[0] ? image.message : "write failed");
    png_image_free(&image);
    return false;
  }
  return true;
}

static bool write_ppm(const char *path, int32_t w, int32_t h,
                      const uint8_t *rgba, char *err, size_t err_sz) {
  FILE *f = fopen(path, "wb");
  if (!f) {
    snprintf(err, err_sz, "open %s: %s", path, strerror(errno));
    return false;
  }
  if (fprintf(f, "P6\n%d %d\n255\n", w, h) < 0) {
    snprintf(err, err_sz, "write %s: %s", path, strerror(errno));
    fclose(f);
    return false;
  }
  size_t npix = (size_t)w * (size_t)h;
  uint8_t *rgb = malloc(npix * 3);
  if (!rgb) {
    snprintf(err, err_sz, "out of memory for PPM");
    fclose(f);
    return false;
  }
  for (size_t i = 0; i < npix; i++) {
    rgb[i * 3 + 0] = rgba[i * 4 + 0];
    rgb[i * 3 + 1] = rgba[i * 4 + 1];
    rgb[i * 3 + 2] = rgba[i * 4 + 2];
  }
  bool ok = fwrite(rgb, 1, npix * 3, f) == npix * 3;
  if (!ok) snprintf(err, err_sz, "write %s: %s", path, strerror(errno));
  free(rgb);
  if (fclose(f) != 0 && ok) {
    snprintf(err, err_sz, "close %s: %s", path, strerror(errno));
    ok = false;
  }
  return ok;
}

/* ------------------------------------------------------------------------- */
/* option parsing / usage                                                    */

static void print_usage(FILE *out, const char *argv0) {
  fprintf(out,
          "usage: %s --page <file>|--html <string> [options]\n"
          "\n"
          "Phase 0 thin host for the hn MoonBit/wasm engine (Wasmtime + WASI +\n"
          "hn:os). Runs the guest's `_start` headlessly and writes the frame from\n"
          "hn:os/frame.present to PNG (or PPM if --out ends in .ppm).\n"
          "\n"
          "options:\n"
          "  --page <file>       page HTML file served through hn:os/app.page\n"
          "  --html <string>     inline page HTML (alternative to --page)\n"
          "  --wasm <file>       guest wasm (default: %s)\n"
          "  --app-root <dir>    root for hn:os/app.asset (default: dir of --page,\n"
          "                      else cwd)\n"
          "  --out <file>        output image: .png (libpng) or .ppm (P6)\n"
          "  --width <n>         viewport width reported to guest (default %d)\n"
          "  --height <n>        viewport height reported to guest (default %d)\n"
          "  --frames <n>        frames to accept before event.poll returns quit\n"
          "                      (default %d; only the last frame is written; in\n"
          "                      --window/--events mode optional present limit)\n"
          "  --window            open a native macOS window and run the event loop\n"
          "  --events <file>     synthetic event script (move/down/up/scroll/key/\n"
          "                      wait/close; # comments); headless or with --window\n"
          "  --timeout-ms <n>    wall-clock budget; 0 disables (default %d)\n"
          "  --bench             print detailed timings/counters to stdout\n"
          "  --headless          headless mode (default in Phase 0; accepted for CLI\n"
          "                      compatibility)\n"
          "  --verbose           trace every hn:os call to stderr\n"
          "  --help              show this help\n",
          argv0, HN_WASM_REL_PATH, HN_DEFAULT_WIDTH, HN_DEFAULT_HEIGHT,
          HN_DEFAULT_FRAMES, HN_DEFAULT_TIMEOUT_MS);
}

static bool parse_i32(const char *s, int32_t *out) {
  if (!s || !*s) return false;
  char *end = NULL;
  errno = 0;
  long v = strtol(s, &end, 10);
  if (errno || !end || *end || v < INT32_MIN || v > INT32_MAX) return false;
  *out = (int32_t)v;
  return true;
}

static bool parse_i64(const char *s, int64_t *out) {
  if (!s || !*s) return false;
  char *end = NULL;
  errno = 0;
  long long v = strtoll(s, &end, 10);
  if (errno || !end || *end) return false;
  *out = (int64_t)v;
  return true;
}

/* Returns 0 to continue, 1 for --help, 2 for usage error. */
static int parse_args(hn_host_t *st, int argc, char **argv) {
  st->width = HN_DEFAULT_WIDTH;
  st->height = HN_DEFAULT_HEIGHT;
  st->frames = HN_DEFAULT_FRAMES;
  st->timeout_ms = HN_DEFAULT_TIMEOUT_MS;
  st->headless = true;
  st->window_mode = false;
  st->interactive = false;
  st->frames_limited = false;
  bool frames_given = false;
  for (int i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (strcmp(a, "--help") == 0 || strcmp(a, "-h") == 0) {
      return 1;
    } else if (strcmp(a, "--page") == 0 && i + 1 < argc) {
      st->page_path = argv[++i];
    } else if (strcmp(a, "--html") == 0 && i + 1 < argc) {
      st->html = argv[++i];
    } else if (strcmp(a, "--wasm") == 0 && i + 1 < argc) {
      st->wasm_path = argv[++i];
    } else if (strcmp(a, "--app-root") == 0 && i + 1 < argc) {
      st->app_root = argv[++i];
    } else if (strcmp(a, "--out") == 0 && i + 1 < argc) {
      st->out_path = argv[++i];
    } else if (strcmp(a, "--width") == 0 && i + 1 < argc) {
      if (!parse_i32(argv[++i], &st->width)) return 2;
    } else if (strcmp(a, "--height") == 0 && i + 1 < argc) {
      if (!parse_i32(argv[++i], &st->height)) return 2;
    } else if (strcmp(a, "--frames") == 0 && i + 1 < argc) {
      if (!parse_i32(argv[++i], &st->frames)) return 2;
      frames_given = true;
    } else if (strcmp(a, "--events") == 0 && i + 1 < argc) {
      st->events_path = argv[++i];
    } else if (strcmp(a, "--window") == 0) {
      st->window_mode = true;
    } else if (strcmp(a, "--timeout-ms") == 0 && i + 1 < argc) {
      if (!parse_i64(argv[++i], &st->timeout_ms)) return 2;
    } else if (strcmp(a, "--bench") == 0) {
      st->bench = true;
    } else if (strcmp(a, "--headless") == 0) {
      st->headless = true;
    } else if (strcmp(a, "--verbose") == 0) {
      st->verbose = true;
    } else {
      fprintf(stderr, "[host] unknown or incomplete option: %s\n", a);
      return 2;
    }
  }
  if ((st->page_path && st->html) || (!st->page_path && !st->html)) {
    fprintf(stderr, "[host] exactly one of --page or --html is required\n");
    return 2;
  }
  if (st->width <= 0 || st->height <= 0 || st->width > HN_MAX_FRAME_DIM ||
      st->height > HN_MAX_FRAME_DIM) {
    fprintf(stderr, "[host] invalid viewport %dx%d\n", st->width, st->height);
    return 2;
  }
  st->interactive = st->window_mode || st->events_path != NULL;
  if (st->interactive) {
    st->frames_limited = frames_given;
    if (!frames_given) st->frames = 0;
  } else {
    st->frames_limited = true;
    if (!frames_given) st->frames = HN_DEFAULT_FRAMES;
  }
  if (st->frames_limited && st->frames < 1) {
    fprintf(stderr, "[host] --frames must be >= 1\n");
    return 2;
  }
  if (st->window_mode && !hn_window_supported()) {
    fprintf(stderr, "[host] --window: this build has no native window backend\n");
    return 2;
  }
  return 0;
}

/* ------------------------------------------------------------------------- */
/* default wasm lookup                                                       */

static bool resolve_default_wasm(char *out, size_t out_sz) {
  char cwd[PATH_MAX];
  if (getcwd(cwd, sizeof(cwd))) {
    snprintf(out, out_sz, "%s/%s", cwd, HN_WASM_REL_PATH);
    if (access(out, R_OK) == 0) return true;
  }
  char exe[PATH_MAX];
  size_t exe_sz = 0;
  if (!get_self_path(exe, sizeof(exe), &exe_sz)) return false;
  char *dir = dirname(exe);
  /* host/build/hn-host -> repo root is two levels up; also try one level. */
  char cand[PATH_MAX];
  snprintf(cand, sizeof(cand), "%s", dir);
  for (int up = 0; up < 3; up++) {
    char *d = dirname(cand);
    snprintf(cand, sizeof(cand), "%s", d);
    char p[PATH_MAX];
    int n = snprintf(p, sizeof(p), "%s/%s", cand, HN_WASM_REL_PATH);
    if (n > 0 && (size_t)n < sizeof(p) && access(p, R_OK) == 0) {
      snprintf(out, out_sz, "%s", p);
      return true;
    }
  }
  return false;
}

/* ------------------------------------------------------------------------- */
/* main host entry                                                           */

static int run_guest(hn_host_t *st) {
  int rc = 0;
  char *wasm_file = NULL;
  uint8_t *wasm_bytes = NULL;
  size_t wasm_len = 0;
  wasm_engine_t *engine = NULL;
  wasmtime_module_t *module = NULL;
  wasmtime_store_t *store = NULL;
  wasmtime_linker_t *linker = NULL;
  wasmtime_instance_t instance;
  char err[512];

  st->t_start_ns = now_ns();

  /* 1. page bytes + app root */
  if (st->page_path) {
    char msg[512];
    if (!read_entire_file(st->page_path, &st->page, &st->page_len, msg,
                          sizeof(msg))) {
      fprintf(stderr, "[host] page: %s\n", msg);
      return 1;
    }
  } else {
    st->page_len = strlen(st->html);
    st->page = malloc(st->page_len ? st->page_len : 1);
    if (!st->page) {
      fprintf(stderr, "[host] out of memory for --html\n");
      return 1;
    }
    memcpy(st->page, st->html, st->page_len);
  }
  st->page_fnv = fnv1a64(st->page, st->page_len);
  if (st->events_path) {
    char serr[512];
    if (!script_parse_file(st, serr, sizeof(serr))) {
      fprintf(stderr, "[host] --events: %s\n", serr);
      return 2;
    }
  }

  if (st->app_root) {
    if (!realpath(st->app_root, st->app_root_real)) {
      fprintf(stderr, "[host] --app-root %s: %s\n", st->app_root,
              strerror(errno));
      return 2;
    }
    st->have_app_root = true;
  } else if (st->page_path) {
    char tmp[PATH_MAX];
    snprintf(tmp, sizeof(tmp), "%s", st->page_path);
    char *dir = dirname(tmp);
    if (!realpath(dir, st->app_root_real)) {
      fprintf(stderr, "[host] app root (dir of --page): %s\n", strerror(errno));
      return 2;
    }
    st->have_app_root = true;
  } else {
    if (!realpath(".", st->app_root_real)) {
      fprintf(stderr, "[host] app root (cwd): %s\n", strerror(errno));
      return 2;
    }
    st->have_app_root = true;
  }

  /* 2. wasm path */
  if (st->wasm_path) {
    wasm_file = strdup(st->wasm_path);
  } else {
    char def[PATH_MAX];
    if (!resolve_default_wasm(def, sizeof(def))) {
      fprintf(stderr,
              "[host] no --wasm given and default %s not found (build engine "
              "first or pass --wasm)\n",
              HN_WASM_REL_PATH);
      return 2;
    }
    wasm_file = strdup(def);
  }
  if (!wasm_file) {
    fprintf(stderr, "[host] out of memory\n");
    return 1;
  }
  fprintf(stderr, "[host] wasm=%s\n", wasm_file);
  fprintf(stderr, "[host] page=%s (%zu bytes, fnv=0x%016llx) app_root=%s\n",
          st->page_path ? st->page_path : "<--html>", st->page_len,
          (unsigned long long)st->page_fnv, st->app_root_real);
  fprintf(stderr,
          "[host] viewport=%dx%d frames=%d timeout_ms=%lld headless=%s "
          "interactive=%s window=%s events=%s\n",
          st->width, st->height, st->frames, (long long)st->timeout_ms,
          st->interactive ? "no" : "yes", st->interactive ? "yes" : "no",
          st->window_mode ? "yes" : "no",
          st->events_path ? st->events_path : "(none)");

  /* 3. read + compile wasm */
  int64_t t0 = now_ns();
  if (!read_entire_file(wasm_file, &wasm_bytes, &wasm_len, err, sizeof(err))) {
    fprintf(stderr, "[host] wasm: %s\n", err);
    free(wasm_file);
    return 1;
  }
  st->wasm_read_ms = ns_to_ms(now_ns() - t0);

  engine = wasm_engine_new();
  if (!engine) {
    fprintf(stderr, "[host] wasm_engine_new failed\n");
    rc = 1;
    goto cleanup;
  }
  t0 = now_ns();
  wasmtime_error_t *werr =
      wasmtime_module_new(engine, wasm_bytes, wasm_len, &module);
  st->wasm_compile_ms = ns_to_ms(now_ns() - t0);
  if (werr) {
    print_wasmtime_error(werr, "wasmtime_module_new");
    rc = 1;
    goto cleanup;
  }

  /* 4. store + WASI + hn:os linker definitions */
  store = wasmtime_store_new(engine, NULL, NULL);
  if (!store) {
    fprintf(stderr, "[host] wasmtime_store_new failed\n");
    rc = 1;
    goto cleanup;
  }
  wasmtime_context_t *ctx = wasmtime_store_context(store);
  wasi_config_t *wasi = wasi_config_new();
  if (!wasi) {
    fprintf(stderr, "[host] wasi_config_new failed\n");
    rc = 1;
    goto cleanup;
  }
  wasi_config_inherit_stdout(wasi);
  wasi_config_inherit_stderr(wasi);
  werr = wasmtime_context_set_wasi(ctx, wasi);
  if (werr) {
    print_wasmtime_error(werr, "wasmtime_context_set_wasi");
    rc = 1;
    goto cleanup;
  }
  linker = wasmtime_linker_new(engine);
  if (!linker) {
    fprintf(stderr, "[host] wasmtime_linker_new failed\n");
    rc = 1;
    goto cleanup;
  }
  werr = wasmtime_linker_define_wasi(linker);
  if (werr) {
    print_wasmtime_error(werr, "wasmtime_linker_define_wasi");
    rc = 1;
    goto cleanup;
  }

  struct {
    const char *module;
    const char *name;
    wasm_valkind_t params[12];
    size_t nparams;
    wasm_valkind_t result;
    bool has_result;
    wasmtime_func_callback_t cb;
  } defs[] = {
      {"hn:os/app", "page", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32, true,
       cb_app_page},
      {"hn:os/app", "asset", {WASM_I32, WASM_I32, WASM_I32, WASM_I32}, 4,
       WASM_I32, true, cb_app_asset},
      {"hn:os/app", "width", {0, 0, 0, 0}, 0, WASM_I32, true, cb_app_width},
      {"hn:os/app", "height", {0, 0, 0, 0}, 0, WASM_I32, true, cb_app_height},
      {"hn:os/diag", "log", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32, false,
       cb_diag_log},
      {"hn:os/frame", "present", {WASM_I32, WASM_I32, WASM_I32, WASM_I32}, 4,
       WASM_I32, true, cb_frame_present},
      {"hn:os/time", "now_ms", {0, 0, 0, 0}, 0, WASM_I64, true, cb_time_now_ms},
      {"hn:os/event", "poll", {WASM_I32, 0, 0, 0}, 1, WASM_I32, true,
       cb_event_poll},
      {"hn:os/app", "interactive", {0, 0, 0, 0}, 0, WASM_I32, true,
       cb_app_interactive},
      {"hn:os/window", "open",
       {WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32},
       7, WASM_I32, true, cb_window_open},
      {"hn:os/window", "set_title", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32,
       false, cb_window_set_title},
      {"hn:os/window", "set_click_through", {WASM_I32, 0, 0, 0}, 1, WASM_I32,
       false, cb_window_set_click_through},
      {"hn:os/window", "cursor", {WASM_I32, 0, 0, 0}, 1, WASM_I32, false,
       cb_window_cursor},
      {"hn:os/window", "close", {0, 0, 0, 0}, 0, WASM_I32, false,
       cb_window_close},
      {"hn:os/event", "next", {WASM_I32, WASM_I32, WASM_I32, 0}, 3, WASM_I32,
       true, cb_event_next},
      {"hn:os/app", "sidecar_css", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32,
       true, cb_app_sidecar_css},
      {"hn:os/text", "available", {0, 0, 0, 0}, 0, WASM_I32, true,
       cb_text_available},
      {"hn:os/text", "shape",
       {WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32,
        WASM_I32, WASM_I32, 0, 0, 0},
       9, WASM_I32, true, cb_text_shape},
      {"hn:os/text", "raster_glyph",
       {WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, 0, 0, 0}, 5,
       WASM_I32, true, cb_text_raster_glyph},
  };
  for (size_t i = 0; i < sizeof(defs) / sizeof(defs[0]); i++) {
    wasm_valtype_vec_t ps, rs;
    wasm_valtype_vec_new_uninitialized(&ps, defs[i].nparams);
    for (size_t j = 0; j < defs[i].nparams; j++)
      ps.data[j] = wasm_valtype_new(defs[i].params[j]);
    if (defs[i].has_result) {
      wasm_valtype_vec_new_uninitialized(&rs, 1);
      rs.data[0] = wasm_valtype_new(defs[i].result);
    } else {
      wasm_valtype_vec_new_empty(&rs);
    }
    wasm_functype_t *ft = wasm_functype_new(&ps, &rs);
    werr = wasmtime_linker_define_func(linker, defs[i].module,
                                        strlen(defs[i].module), defs[i].name,
                                        strlen(defs[i].name), ft, defs[i].cb, st,
                                        NULL);
    wasm_functype_delete(ft);
    if (werr) {
      char where[128];
      snprintf(where, sizeof(where), "define %s.%s", defs[i].module,
               defs[i].name);
      print_wasmtime_error(werr, where);
      rc = 1;
      goto cleanup;
    }
  }

  /* 5. instantiate + call _start */
  t0 = now_ns();
  wasm_trap_t *trap = NULL;
  werr = wasmtime_linker_instantiate(linker, ctx, module, &instance, &trap);
  st->instantiate_ms = ns_to_ms(now_ns() - t0);
  if (werr) {
    print_wasmtime_error(werr, "wasmtime_linker_instantiate");
    rc = 1;
    goto cleanup;
  }
  if (trap) {
    print_trap(trap, "instantiate");
    rc = 1;
    goto cleanup;
  }
  wasmtime_extern_t start;
  if (!wasmtime_instance_export_get(ctx, &instance, "_start", 6, &start) ||
      start.kind != WASMTIME_EXTERN_FUNC) {
    fprintf(stderr, "[host] wasm module has no exported `_start` function\n");
    rc = 1;
    goto cleanup;
  }
  fprintf(stderr, "[host] running _start...\n");
  t0 = now_ns();
  werr = wasmtime_func_call(ctx, &start.of.func, NULL, 0, NULL, 0, &trap);
  st->run_ms = ns_to_ms(now_ns() - t0);
  if (werr) {
    print_wasmtime_error(werr, "call _start");
    rc = 1;
    goto cleanup;
  }
  if (trap) {
    print_trap(trap, "_start");
    rc = 1;
    goto cleanup;
  }

  /* 6. output */
  if (st->frame_count == 0) {
    fprintf(stderr,
            "[host] guest exited without presenting a frame (present calls=%d, "
            "errors=%d)\n",
            st->present_calls, st->present_errors);
    if (st->out_path) rc = 3;
  } else {
    fprintf(stderr, "[host] guest finished: frames=%d last=%dx%d rgba=%zu\n",
            st->frame_count, st->frame_w, st->frame_h, st->frame_len);
    if (st->out_path) {
      t0 = now_ns();
      bool ok;
      if (str_ends_with_ci(st->out_path, ".ppm")) {
        ok = write_ppm(st->out_path, st->frame_w, st->frame_h, st->frame,
                       err, sizeof(err));
      } else {
        ok = write_png(st->out_path, st->frame_w, st->frame_h, st->frame, err,
                       sizeof(err));
      }
      st->image_ms = ns_to_ms(now_ns() - t0);
      if (!ok) {
        fprintf(stderr, "[host] write %s: %s\n", st->out_path, err);
        rc = 1;
        goto cleanup;
      }
      struct stat sb;
      size_t out_bytes = (stat(st->out_path, &sb) == 0) ? (size_t)sb.st_size : 0;
      fprintf(stderr,
              "[host] wrote %s (%zu bytes, %s, %.2f ms)\n", st->out_path,
              out_bytes, str_ends_with_ci(st->out_path, ".ppm") ? "PPM" : "PNG",
              st->image_ms);
    }
  }

  if (st->timeout_hit) {
    fprintf(stderr,
            "[host] note: wall-clock budget %lld ms was hit (guest kept "
            "running until poll/present returned quit)\n",
            (long long)st->timeout_ms);
  }

cleanup:
  if (st->win_open) {
    hn_window_close();
    st->win_open = false;
  }
  hn_text_shutdown();
  script_free(&st->script);
  if (linker) wasmtime_linker_delete(linker);
  if (store) wasmtime_store_delete(store);
  if (module) wasmtime_module_delete(module);
  if (engine) wasm_engine_delete(engine);
  free(wasm_bytes);
  free(wasm_file);

  double total_ms = ns_to_ms(now_ns() - st->t_start_ns);
  size_t rss = rss_kb();
  size_t host_bytes = self_size_bytes();
  if (rc == 0 || rc == 3) {
    fprintf(stderr,
            "[host] done: rc=%d total_ms=%.2f rss_kb=%zu host_bytes=%zu "
            "wasm_bytes=%zu\n",
            rc, total_ms, rss, host_bytes, wasm_len);
  }
  if (st->bench) {
    printf("[bench] host=%s host_bytes=%zu\n",
           st->window_mode ? "window" : "headless", host_bytes);
    printf("[bench] wasm_bytes=%zu read_ms=%.3f compile_ms=%.3f "
           "instantiate_ms=%.3f\n",
           wasm_len, st->wasm_read_ms, st->wasm_compile_ms,
           st->instantiate_ms);
    printf("[bench] page_bytes=%zu page_fnv=0x%016llx app_root=%s\n",
           st->page_len, (unsigned long long)st->page_fnv, st->app_root_real);
    printf("[bench] run_ms=%.3f frames=%d frame=%dx%d rgba_bytes=%zu "
           "frame_fnv=0x%016llx\n",
           st->run_ms, st->frame_count, st->frame_w, st->frame_h,
           st->frame_len, (unsigned long long)st->frame_fnv);
    printf("[bench] present_calls=%d present_errors=%d present_copy_ms=%.3f "
           "present_bytes=%llu avg_present_ms=%.4f\n",
           st->present_calls, st->present_errors, st->present_copy_ms,
           (unsigned long long)st->present_bytes_total,
           st->present_calls > 0
               ? st->present_copy_ms / (double)st->present_calls
               : 0.0);
    printf("[bench] image_ms=%.3f out=%s\n", st->image_ms,
           st->out_path ? st->out_path : "-");
    printf("[bench] calls: page=%d asset=%d width=%d height=%d log=%d "
           "log_bytes=%llu poll=%d\n",
           st->page_calls, st->asset_calls, st->width_calls, st->height_calls,
           st->log_calls, (unsigned long long)st->log_bytes, st->poll_calls);
    printf("[bench] total_ms=%.3f rss_kb=%zu\n", total_ms, rss);
    fflush(stdout);
  }
  return rc;
}

/* Standalone C entry point (also callable from a MoonBit native shim). */
int hn_host_main(int argc, char **argv) {
  hn_host_t st;
  memset(&st, 0, sizeof(st));
  const char *argv0 = (argc > 0 && argv[0]) ? argv[0] : "hn-host";
  int pr = parse_args(&st, argc, argv);
  if (pr == 1) {
    print_usage(stdout, argv0);
    return 0;
  }
  if (pr == 2) {
    print_usage(stderr, argv0);
    return 2;
  }
  int rc = run_guest(&st);
  free(st.page);
  free(st.frame);
  free(st.sidecar);
  return rc;
}

#ifndef HN_HOST_NO_MAIN
int main(int argc, char **argv) { return hn_host_main(argc, argv); }
#endif
