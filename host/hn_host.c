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
 * M3 (`hn:os` ABI v0.4, additive):
 *   hn:os/system request(url_ptr, url_len, body_ptr, body_len, out_ptr, out_cap) -> i32
 *   hn:os/net    connect(host_ptr, host_len, port) -> i32
 *   hn:os/net    read(fd, out_ptr, out_cap) -> i32
 *   hn:os/net    write(fd, ptr, len) -> i32
 *   hn:os/net    close(fd) -> ()
 *   `--allow-host h1,h2` / $HN_ALLOW_HOST gates net.connect ("*" = all, empty =
 *   deny all); sys:// local bridge routes are always allowed. Raw TCP only
 *   (no TLS); blocking M3 client with 5 s connect / 10 s IO timeouts.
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

#include <ctype.h>
#include <zlib.h>
#ifdef HN_HAVE_TLS
#include <openssl/ssl.h>
#include <openssl/err.h>
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <netdb.h>
#include <poll.h>
#include <pthread.h>
#include <regex.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#include <libgen.h>
#include <png.h>
#include <wasmtime.h>
#include <wasmtime/config.h>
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

/* M3: sys:// local bridge + raw TCP limits. */
#define HN_SYS_MAX_URL 8192
#define HN_SYS_MAX_BODY (64u * 1024u)
#define HN_SYS_FRAG_CAP 8192
#define HN_SYS_CLIP_BYTES 4096
#define HN_STORE_MAX_ENTRIES 64
#define HN_STORE_KEY_MAX 256
#define HN_STORE_VAL_MAX 1024
#define HN_NET_MAX_FDS 16
#define HN_NET_CONNECT_TIMEOUT_MS 5000
#define HN_NET_IO_TIMEOUT_S 10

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

/* hn:os/net error codes (engine/README.md ABI v0.4). */
#define HN_NET_ERR_FAIL (-1)
#define HN_NET_ERR_ARG (-2)
#define HN_NET_ERR_DENIED (-3)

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
  const char *extra_css_path;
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
  const char *allow_host; /* --allow-host list; NULL -> $HN_ALLOW_HOST */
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
  bool frame_fnv_stale;
  double win_present_ms_total;
  int win_present_timed;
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

  /* M3 daemon (stdin JSON-lines subset) */
  bool daemon;
  char *owned_page_path;
  char *owned_extra_css;
  bool reload_pending;
  int32_t ime_caret_x, ime_caret_y, ime_caret_w, ime_caret_h;
  wasmtime_context_t *wasm_ctx;
  wasm_engine_t *engine_ref;
  uint64_t max_memory_bytes;
  int exec_budget_ms;
  bool shot_waiting;
  char shot_path[1024];
  int64_t shot_wait_start;
  int64_t last_ev_pop_ms;
  char geom_key[PATH_MAX];
  int32_t geom_last_x, geom_last_y;
  int64_t geom_last_check_ms;
  volatile bool epoch_stop;
  bool ime_caret_set;
  int pending_event_acks;
  bool daemon_eof;
  char daemon_buf[65536];
  size_t daemon_len;

  /* M3 daemon text/dom: latest DOM snapshots published by engine */
  char *dom_text;
  size_t dom_text_len;
  char *dom_outline;
  size_t dom_outline_len;
  char *dom_title;
  char *dom_values;

  /* M3 audit counters */
  int sys_requests;
  int sys_denied;
  int net_requests;
  int net_denied;
  int dump_cmds;
  bool dump_set;

  /* M3 net fd table: slots 1..HN_NET_MAX_FDS -> host socket fd, -1 = free */
  int net_fds[HN_NET_MAX_FDS + 1];
#ifdef HN_HAVE_TLS
  SSL_CTX *tls_ctx;
  SSL *net_ssl[HN_NET_MAX_FDS + 1];
#endif
  bool tls_insecure;
  const char *tls_ca_path;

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

/* Locate builtin font files without depending on process cwd:
 * 1) HN_ASSET_ROOT/fonts/<file> if HN_ASSET_ROOT is set;
 * 2) <exe_dir>/../assets/fonts/<file> (release layout: bin/hn-host + assets/fonts);
 * 3) <exe_dir>/assets/fonts/<file>;
 * 4) <exe_dir>/../../assets/fonts/<file> (in-repo host/build/hn-host);
 * 5) assets/fonts/<file> (legacy cwd fallback).
 */
static bool resolve_builtin_font(const char *filename, char *out, size_t out_sz) {
  const char *env_root = getenv("HN_ASSET_ROOT");
  if (env_root && *env_root) {
    snprintf(out, out_sz, "%s/fonts/%s", env_root, filename);
    if (access(out, R_OK) == 0) return true;
  }
  char exe[PATH_MAX];
  char dir[PATH_MAX];
  if (get_self_path(exe, sizeof(exe), NULL)) {
    snprintf(dir, sizeof(dir), "%s", exe);
    char *slash = strrchr(dir, '/');
    if (slash) *slash = 0;
    const char *suffixes[] = {"/../share/hn/assets/fonts/", "/../assets/fonts/", "/assets/fonts/", "/../../assets/fonts/"};
    for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
      snprintf(out, out_sz, "%s%s%s", dir, suffixes[i], filename);
      if (access(out, R_OK) == 0) return true;
    }
  }
  snprintf(out, out_sz, "assets/fonts/%s", filename);
  return access(out, R_OK) == 0;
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

/* ------------------------------------------------------------------------- */
/* M3 daemon: stdin JSON-lines subset (single page, headless)                */
/*                                                                           */
/* Ops: ping, event(move/down/up/click/scroll), shot(path), close.            */
/* open/update/list/eval/dom/text/... are NOT supported in this M3 subset.    */
/* Responses are one JSON line on stdout; logs stay on stderr.               */
/* ------------------------------------------------------------------------- */

static bool write_png(const char *path, int32_t w, int32_t h,
                      const uint8_t *rgba, char *err, size_t err_sz);
static bool write_ppm(const char *path, int32_t w, int32_t h,
                      const uint8_t *rgba, char *err, size_t err_sz);

static void manifest_policy_load(const char *html);
static void drain_actions_respond(void);
static void refresh_epoch_deadline(hn_host_t *st);
static void geom_save(const char *key, int32_t x, int32_t y);
static int pclose_pipe(FILE *f);
static void sys_parse_list(const char *spec, char out[16][32], int *out_n);
static int sys_policy_mode; /* forward decl (defined in M3 sys policy section) */
static bool sys_policy_locked; /* host CLI --sys-policy-locked: ignore guest set_policy */
static char sys_policy_token[128]; /* host CLI --sys-policy-token: required guest capability token */

static void daemon_respond(const char *json) {
  fputs(json, stdout);
  fputc('\n', stdout);
  fflush(stdout);
}

static const char *json_field_ptr(const char *line, const char *key) {
  char pat[64];
  snprintf(pat, sizeof(pat), "\"%s\"", key);
  const char *p = strstr(line, pat);
  if (!p) return NULL;
  p += strlen(pat);
  while (*p == ' ' || *p == '\t') p++;
  if (*p != ':') return NULL;
  p++;
  while (*p == ' ' || *p == '\t') p++;
  return p;
}

static int hex4_val(const char *p) {
  int v = 0;
  for (int i = 0; i < 4; i++) {
    char c = p[i];
    int d = -1;
    if (c >= '0' && c <= '9') d = c - '0';
    else if (c >= 'a' && c <= 'f') d = c - 'a' + 10;
    else if (c >= 'A' && c <= 'F') d = c - 'A' + 10;
    if (d < 0) return -1;
    v = v * 16 + d;
  }
  return v;
}

static size_t put_utf8(char *out, size_t i, size_t cap, uint32_t cp) {
  if (cp < 0x80) {
    if (i + 1 < cap) out[i++] = (char)cp;
  } else if (cp < 0x800) {
    if (i + 2 < cap) { out[i++] = (char)(0xC0 | (cp >> 6)); out[i++] = (char)(0x80 | (cp & 0x3F)); }
  } else if (cp < 0x10000) {
    if (i + 3 < cap) {
      out[i++] = (char)(0xE0 | (cp >> 12));
      out[i++] = (char)(0x80 | ((cp >> 6) & 0x3F));
      out[i++] = (char)(0x80 | (cp & 0x3F));
    }
  } else {
    if (i + 4 < cap) {
      out[i++] = (char)(0xF0 | (cp >> 18));
      out[i++] = (char)(0x80 | ((cp >> 12) & 0x3F));
      out[i++] = (char)(0x80 | ((cp >> 6) & 0x3F));
      out[i++] = (char)(0x80 | (cp & 0x3F));
    }
  }
  return i;
}

static bool json_field_str(const char *line, const char *key, char *out,
                           size_t cap) {
  const char *p = json_field_ptr(line, key);
  if (!p || *p != '"') return false;
  p++;
  size_t i = 0;
  while (*p && *p != '"') {
    char c = *p++;
    if (c == '\\' && *p) {
      char esc = *p++;
      if (esc == 'n') c = '\n';
      else if (esc == 'r') c = '\r';
      else if (esc == 't') c = '\t';
      else if (esc == 'b') c = '\b';
      else if (esc == 'f') c = '\f';
      else if (esc == 'u' && strlen(p) >= 4) {
        int h1 = hex4_val(p);
        if (h1 >= 0) {
          p += 4;
          uint32_t cp = (uint32_t)h1;
          if (cp >= 0xD800 && cp <= 0xDBFF && p[0] == '\\' && p[1] == 'u' && strlen(p + 2) >= 4) {
            int h2 = hex4_val(p + 2);
            if (h2 >= 0xDC00 && h2 <= 0xDFFF) {
              cp = 0x10000 + (((uint32_t)h1 - 0xD800) << 10) + ((uint32_t)h2 - 0xDC00);
              p += 6;
            }
          }
          i = put_utf8(out, i, cap, cp);
          continue;
        }
        c = 'u';
      } else {
        c = esc;
      }
    }
    if (i + 1 < cap) out[i++] = c;
  }
  if (*p != '"') return false;
  out[i < cap ? i : cap - 1] = 0;
  return true;
}

static bool json_field_num(const char *line, const char *key, double *out) {
  const char *p = json_field_ptr(line, key);
  if (!p) return false;
  char *end = NULL;
  errno = 0;
  double v = strtod(p, &end);
  if (end == p || errno) return false;
  *out = v;
  return true;
}

static wasm_trap_t *cb_app_publish_text(void *env, wasmtime_caller_t *caller,
                                        const wasmtime_val_t *args, size_t nargs,
                                        wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t ptr = args[0].of.i32, len = args[1].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASM_I32;
  results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/app.publish_text: guest memory export not found");
  if (len < 0 || len > 262144 || ptr < 0 || (len > 0 && !range_ok(mem_size, ptr, len))) {
    fprintf(stderr, "[hn:os] app.publish_text: bad ptr=%d len=%d\n", ptr, len);
    return NULL;
  }
  char *nt = (char *)malloc((size_t)len + 1);
  if (!nt) return NULL;
  if (len > 0) memcpy(nt, base + (size_t)ptr, (size_t)len);
  nt[len] = 0;
  free(st->dom_text);
  st->dom_text = nt;
  st->dom_text_len = (size_t)len;
  results[0].of.i32 = 0;
  return NULL;
}

static wasm_trap_t *cb_app_publish_title(void *env, wasmtime_caller_t *caller,
                                         const wasmtime_val_t *args, size_t nargs,
                                         wasmtime_val_t *results, size_t nresults) {
  (void)nargs; (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t ptr = args[0].of.i32, len = args[1].of.i32;
  uint8_t *base = NULL; size_t mem_size = 0;
  results[0].kind = WASM_I32; results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size)) return NULL;
  if (len < 0 || len > 4096 || ptr < 0 || (len > 0 && !range_ok(mem_size, ptr, len))) return NULL;
  char *nt = (char *)malloc((size_t)len + 1);
  if (!nt) return NULL;
  if (len > 0) memcpy(nt, base + (size_t)ptr, (size_t)len);
  nt[len] = 0;
  free(st->dom_title);
  st->dom_title = nt;
  results[0].of.i32 = 0;
  return NULL;
}

static wasm_trap_t *cb_app_publish_values(void *env, wasmtime_caller_t *caller,
                                         const wasmtime_val_t *args, size_t nargs,
                                         wasmtime_val_t *results, size_t nresults) {
  (void)nargs; (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t ptr = args[0].of.i32, len = args[1].of.i32;
  uint8_t *base = NULL; size_t mem_size = 0;
  results[0].kind = WASM_I32; results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size)) return NULL;
  if (len < 0 || len > 262144 || ptr < 0 || (len > 0 && !range_ok(mem_size, ptr, len))) return NULL;
  char *nv = (char *)malloc((size_t)len + 1);
  if (!nv) return NULL;
  if (len > 0) memcpy(nv, base + (size_t)ptr, (size_t)len);
  nv[len] = 0;
  free(st->dom_values);
  st->dom_values = nv;
  results[0].of.i32 = 0;
  return NULL;
}

static wasm_trap_t *cb_app_publish_dom(void *env, wasmtime_caller_t *caller,
                                       const wasmtime_val_t *args, size_t nargs,
                                       wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t ptr = args[0].of.i32, len = args[1].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASM_I32;
  results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/app.publish_dom: guest memory export not found");
  if (len < 0 || len > 262144 || ptr < 0 || (len > 0 && !range_ok(mem_size, ptr, len))) {
    fprintf(stderr, "[hn:os] app.publish_dom: bad ptr=%d len=%d\n", ptr, len);
    return NULL;
  }
  char *nd = (char *)malloc((size_t)len + 1);
  if (!nd) return NULL;
  if (len > 0) memcpy(nd, base + (size_t)ptr, (size_t)len);
  nd[len] = 0;
  free(st->dom_outline);
  st->dom_outline = nd;
  st->dom_outline_len = (size_t)len;
  if (st->verbose) fprintf(stderr, "[hn:os] publish_dom len=%d first=\"%.40s\"\n", len, nd);
  results[0].of.i32 = 0;
  return NULL;
}

static wasm_trap_t *cb_app_publish_dump(void *env, wasmtime_caller_t *caller,
                                        const wasmtime_val_t *args, size_t nargs,
                                        wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t ptr = args[0].of.i32, len = args[1].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASM_I32;
  results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/app.publish_dump: guest memory export not found");
  if (len < 0 || len > 32 || ptr < 0 || (len > 0 && !range_ok(mem_size, ptr, len))) return NULL;
  char buf[33];
  if (len > 0) memcpy(buf, base + (size_t)ptr, (size_t)len);
  buf[len] = 0;
  st->dump_cmds = atoi(buf);
  st->dump_set = true;
  results[0].of.i32 = 0;
  return NULL;
}

static void json_escape_into(const char *in, char *out, size_t cap) {
  size_t o = 0;
  for (const unsigned char *p = (const unsigned char *)in; *p && o + 7 < cap; p++) {
    if (*p == '"' || *p == '\\') { out[o++] = '\\'; out[o++] = (char)*p; }
    else if (*p == '\n') { out[o++] = '\\'; out[o++] = 'n'; }
    else if (*p == '\r') { out[o++] = '\\'; out[o++] = 'r'; }
    else if (*p == '\t') { out[o++] = '\\'; out[o++] = 't'; }
    else if (*p < 0x20) { o += (size_t)snprintf(out + o, cap - o, "\\u%04x", (unsigned)*p); }
    else out[o++] = (char)*p;
  }
  if (cap) out[o < cap ? o : cap - 1] = 0;
}

/* Tiny JS-like expression evaluator for daemon eval subset:
 * numbers, 'strings', true/false/null, + - * / % !, == != < <= > >=, && ||, parentheses.
 * Returns a JS-like value string (numbers formatted; booleans true/false; + on strings concatenates). */
typedef enum { EV_NUM, EV_STR, EV_BOOL, EV_NULL } ev_type_t;
typedef struct { ev_type_t t; double n; int b; char s[512]; } ev_val_t;
typedef struct { const char *p; int err; } ev_parser_t;

static void ev_skip(ev_parser_t *e) {
  while (*e->p == ' ' || *e->p == '\t' || *e->p == '\n' || *e->p == '\r') e->p++;
}

static ev_val_t ev_num(double v) { ev_val_t r; memset(&r, 0, sizeof(r)); r.t = EV_NUM; r.n = v; return r; }
static ev_val_t ev_bool(int b) { ev_val_t r; memset(&r, 0, sizeof(r)); r.t = EV_BOOL; r.b = b ? 1 : 0; return r; }
static ev_val_t ev_null(void) { ev_val_t r; memset(&r, 0, sizeof(r)); r.t = EV_NULL; return r; }
static ev_val_t ev_str(const char *s) { ev_val_t r; memset(&r, 0, sizeof(r)); r.t = EV_STR; snprintf(r.s, sizeof(r.s), "%s", s); return r; }

static bool ev_truthy(const ev_val_t *v) {
  if (v->t == EV_NULL) return false;
  if (v->t == EV_BOOL) return v->b != 0;
  if (v->t == EV_NUM) return v->n != 0.0;
  return v->s[0] != 0;
}

static void ev_to_str(const ev_val_t *v, char *out, size_t cap) {
  if (v->t == EV_STR) snprintf(out, cap, "%s", v->s);
  else if (v->t == EV_BOOL) snprintf(out, cap, "%s", v->b ? "true" : "false");
  else if (v->t == EV_NULL) snprintf(out, cap, "null");
  else if (fabs(v->n - round(v->n)) < 1e-9 && fabs(v->n) < 1e15) snprintf(out, cap, "%.0f", v->n);
  else snprintf(out, cap, "%.12g", v->n);
}

static ev_val_t ev_expr(ev_parser_t *e);

static ev_val_t ev_factor(ev_parser_t *e) {
  ev_skip(e);
  if (*e->p == '(') {
    e->p++;
    ev_val_t v = ev_expr(e);
    ev_skip(e);
    if (*e->p != ')') { e->err = 1; return ev_num(0); }
    e->p++;
    return v;
  }
  if (*e->p == '!' ) {
    e->p++;
    ev_val_t v = ev_factor(e);
    return ev_bool(!ev_truthy(&v));
  }
  if (*e->p == '-' || *e->p == '+') {
    char op = *e->p++;
    ev_val_t v = ev_factor(e);
    if (v.t != EV_NUM) { e->err = 1; return ev_num(0); }
    return ev_num(op == '-' ? -v.n : v.n);
  }
  if (*e->p == '"' || *e->p == '\'') {
    char q = *e->p++;
    char buf[512];
    size_t o = 0;
    while (*e->p && *e->p != q && o + 2 < sizeof(buf)) {
      char c = *e->p++;
      if (c == '\\' && *e->p) {
        c = *e->p++;
        if (c == 'n') c = '\n';
        else if (c == 't') c = '\t';
      }
      buf[o++] = c;
    }
    if (*e->p != q) { e->err = 1; return ev_num(0); }
    e->p++;
    buf[o] = 0;
    return ev_str(buf);
  }
  if (!strncmp(e->p, "true", 4) && !isalnum((unsigned char)e->p[4])) { e->p += 4; return ev_bool(1); }
  if (!strncmp(e->p, "false", 5) && !isalnum((unsigned char)e->p[5])) { e->p += 5; return ev_bool(0); }
  if (!strncmp(e->p, "null", 4) && !isalnum((unsigned char)e->p[4])) { e->p += 4; return ev_null(); }
  char *end = NULL;
  errno = 0;
  double v = strtod(e->p, &end);
  if (end == e->p || errno) { e->err = 1; return ev_num(0); }
  e->p = end;
  return ev_num(v);
}

static ev_val_t ev_term(ev_parser_t *e) {
  ev_val_t v = ev_factor(e);
  for (;;) {
    ev_skip(e);
    char op = *e->p;
    if (op != '*' && op != '/' && op != '%') break;
    e->p++;
    ev_val_t r = ev_factor(e);
    if (v.t != EV_NUM || r.t != EV_NUM) { e->err = 1; return ev_num(0); }
    if (op == '*') v.n *= r.n;
    else if (op == '/') { if (r.n == 0) { e->err = 1; return ev_num(0); } v.n /= r.n; }
    else { if (r.n == 0) { e->err = 1; return ev_num(0); } v.n = fmod(v.n, r.n); }
  }
  return v;
}

static ev_val_t ev_add(ev_parser_t *e) {
  ev_val_t v = ev_term(e);
  for (;;) {
    ev_skip(e);
    char op = *e->p;
    if (op != '+' && op != '-') break;
    e->p++;
    ev_val_t r = ev_term(e);
    if (op == '+') {
      if (v.t == EV_STR || r.t == EV_STR) {
        char a[512], b[512], c[512];
        ev_to_str(&v, a, sizeof(a));
        ev_to_str(&r, b, sizeof(b));
        snprintf(c, sizeof(c), "%s%s", a, b);
        v = ev_str(c);
      } else if (v.t == EV_NUM && r.t == EV_NUM) {
        v.n += r.n;
      } else { e->err = 1; return ev_num(0); }
    } else {
      if (v.t != EV_NUM || r.t != EV_NUM) { e->err = 1; return ev_num(0); }
      v.n -= r.n;
    }
  }
  return v;
}

static ev_val_t ev_rel(ev_parser_t *e) {
  ev_val_t v = ev_add(e);
  for (;;) {
    ev_skip(e);
    int op = 0;
    if (!strncmp(e->p, "==", 2)) { op = 1; e->p += 2; }
    else if (!strncmp(e->p, "!=", 2)) { op = 2; e->p += 2; }
    else if (!strncmp(e->p, "<=", 2)) { op = 3; e->p += 2; }
    else if (!strncmp(e->p, ">=", 2)) { op = 4; e->p += 2; }
    else if (*e->p == '<') { op = 5; e->p++; }
    else if (*e->p == '>') { op = 6; e->p++; }
    else break;
    ev_val_t r = ev_add(e);
    int cmp = 0;
    if (v.t == EV_STR && r.t == EV_STR) cmp = strcmp(v.s, r.s);
    else if (v.t == EV_NUM && r.t == EV_NUM) cmp = v.n < r.n ? -1 : (v.n > r.n ? 1 : 0);
    else { e->err = 1; return ev_num(0); }
    if (op == 1) v = ev_bool(cmp == 0);
    else if (op == 2) v = ev_bool(cmp != 0);
    else if (op == 3) v = ev_bool(cmp <= 0);
    else if (op == 4) v = ev_bool(cmp >= 0);
    else if (op == 5) v = ev_bool(cmp < 0);
    else v = ev_bool(cmp > 0);
  }
  return v;
}

static ev_val_t ev_and(ev_parser_t *e) {
  ev_val_t v = ev_rel(e);
  for (;;) {
    ev_skip(e);
    if (strncmp(e->p, "&&", 2) != 0) break;
    e->p += 2;
    ev_val_t r = ev_rel(e);
    if (!ev_truthy(&v)) { /* keep v */ } else { v = r; }
  }
  return v;
}

static ev_val_t ev_or(ev_parser_t *e) {
  ev_val_t v = ev_and(e);
  for (;;) {
    ev_skip(e);
    if (strncmp(e->p, "||", 2) != 0) break;
    e->p += 2;
    ev_val_t r = ev_and(e);
    if (ev_truthy(&v)) { /* keep v */ } else { v = r; }
  }
  return v;
}

static ev_val_t ev_expr(ev_parser_t *e) { return ev_or(e); }

static bool eval_expression(const char *src, char *out, size_t cap) {
  ev_parser_t e = {src, 0};
  ev_val_t v = ev_expr(&e);
  ev_skip(&e);
  if (e.err || *e.p != 0) return false;
  ev_to_str(&v, out, cap);
  return true;
}

static void flush_pending_shot(hn_host_t *st, bool only_if_timeout) {
  if (!st->shot_waiting) return;
  if (only_if_timeout && elapsed_ms(st) - st->shot_wait_start < 200) return;
  st->shot_waiting = false;
  char err[256] = {0};
  bool ok = str_ends_with_ci(st->shot_path, ".ppm")
                ? write_ppm(st->shot_path, st->frame_w, st->frame_h, st->frame, err, sizeof(err))
                : write_png(st->shot_path, st->frame_w, st->frame_h, st->frame, err, sizeof(err));
  char buf[1200];
  if (ok) snprintf(buf, sizeof(buf), "{\"ok\":true,\"path\":\"%s\",\"w\":%d,\"h\":%d}", st->shot_path, st->frame_w, st->frame_h);
  else snprintf(buf, sizeof(buf), "{\"ok\":false,\"error\":\"shot failed: %s\"}", err);
  daemon_respond(buf);
}

static void daemon_handle_line(hn_host_t *st, const char *line) {
  char op[32] = {0};
  if (!json_field_str(line, "op", op, sizeof(op)) || !op[0]) {
    daemon_respond("{\"ok\":false,\"error\":\"missing op\"}");
    return;
  }
  if (strcmp(op, "ping") == 0) {
    char buf[256];
    snprintf(buf, sizeof(buf),
             "{\"ok\":true,\"engine\":\"moonbit\",\"impl\":\"moonbit-wasm\",\"w\":%d,\"h\":%d,\"surfaces\":[\"headless\"],\"daemon\":\"m3-subset\"}",
             st->width, st->height);
    daemon_respond(buf);
  } else if (strcmp(op, "event") == 0) {
    char kind[24] = {0};
    if (!json_field_str(line, "kind", kind, sizeof(kind)) || !kind[0]) {
      daemon_respond("{\"ok\":false,\"error\":\"event: missing kind\"}");
      return;
    }
    double x = 0, y = 0, dx = 0, dy = 0;
    json_field_num(line, "x", &x);
    json_field_num(line, "y", &y);
    json_field_num(line, "dx", &dx);
    json_field_num(line, "dy", &dy);
    char target[128] = {0};
    json_field_str(line, "target", target, sizeof(target));
    hn_event_t ev;
    memset(&ev, 0, sizeof(ev));
    if (target[0]) {
      size_t tl = strlen(target);
      if (tl > HN_EVENT_TEXT_MAX) tl = HN_EVENT_TEXT_MAX;
      memcpy(ev.text, target, tl);
      ev.text_len = (int32_t)tl;
    }
    bool ok = true;
    if (strcmp(kind, "click") == 0) {
      ev.kind = HN_EV_DOWN;
      ev.x = (float)x; ev.y = (float)y;
      ok = evq_push(st, &ev);
      ev.kind = HN_EV_UP;
      ok = evq_push(st, &ev) && ok;
    } else if (strcmp(kind, "move") == 0 || strcmp(kind, "down") == 0 ||
               strcmp(kind, "up") == 0) {
      ev.kind = strcmp(kind, "move") == 0 ? HN_EV_MOVE
                : (strcmp(kind, "down") == 0 ? HN_EV_DOWN : HN_EV_UP);
      ev.x = (float)x; ev.y = (float)y;
      ok = evq_push(st, &ev);
    } else if (strcmp(kind, "scroll") == 0) {
      ev.kind = HN_EV_SCROLL;
      ev.x = (float)x; ev.y = (float)y;
      ev.dx = (float)dx; ev.dy = (float)dy;
      ok = evq_push(st, &ev);
    } else if (strcmp(kind, "input") == 0 || strcmp(kind, "change") == 0) {
      char val[512] = {0};
      json_field_str(line, "value", val, sizeof(val));
      if (!target[0]) {
        daemon_respond("{\"ok\":false,\"error\":\"event input/change requires target id\"}");
        return;
      }
      ev.kind = 13; /* EV_INPUT_SET: text = target_id + "\t" + new_value */
      size_t tl1 = strlen(target), tl2 = strlen(val);
      if (tl1 + 1 + tl2 >= sizeof(ev.text)) tl2 = sizeof(ev.text) - 1 - tl1;
      memcpy(ev.text, target, tl1);
      ev.text[tl1] = '\t';
      if (tl2 > 0) memcpy(ev.text + tl1 + 1, val, tl2);
      ev.text_len = (int32_t)(tl1 + 1 + tl2);
      ok = evq_push(st, &ev);
    } else if (strcmp(kind, "text") == 0 || strcmp(kind, "input") == 0) {
      /* Synthetic text insertion into focused input/textarea (agent text typing).
       * Use "value" field to avoid matching kind:"text" in naive strstr JSON lookup. */
      char txt[512] = {0};
      json_field_str(line, "value", txt, sizeof(txt));
      size_t tl = strlen(txt);
      if (tl > (size_t)HN_EVENT_TEXT_MAX) tl = (size_t)HN_EVENT_TEXT_MAX;
      if (tl == 0) {
        daemon_respond("{\"ok\":false,\"error\":\"event text: missing non-empty value\"}");
        return;
      }
      ev.kind = HN_EV_TEXT;
      memcpy(ev.text, txt, tl);
      ev.text_len = (int32_t)tl;
      ok = evq_push(st, &ev);
    } else if (strcmp(kind, "ime") == 0 || strcmp(kind, "composition") == 0) {
      char val[512] = {0};
      json_field_str(line, "value", val, sizeof(val));
      int m = 0; /* default kind="ime": composition preview (marked text); pass commit:true or mode:1 to commit */
      const char *mp = json_field_ptr(line, "mode");
      if (mp) { double mv = 0; json_field_num(line, "mode", &mv); m = (int)mv; }
      const char *cp = json_field_ptr(line, "commit");
      if (cp) { if (strncmp(cp, "false", 5) == 0 || *cp == '0') m = 0; else if (strncmp(cp, "true", 4) == 0) m = 1; }
      if (m == 1 && !val[0]) {
        daemon_respond("{\"ok\":false,\"error\":\"ime commit requires value\"}");
        return;
      }
      ev.kind = 12; /* EV_IME */
      ev.key = m;
      size_t tl = strlen(val);
      if (tl > (size_t)HN_EVENT_TEXT_MAX) tl = (size_t)HN_EVENT_TEXT_MAX;
      memcpy(ev.text, val, tl); ev.text_len = (int32_t)tl;
      ok = evq_push(st, &ev);
    } else if (strcmp(kind, "key") == 0 || strcmp(kind, "keydown") == 0 || strcmp(kind, "keyup") == 0) {
      int32_t kcode = 0;
      double kval = 0;
      json_field_num(line, "key", &kval);
      kcode = (int32_t)kval;
      char keyname[32] = {0};
      if (kcode == 0 && json_field_str(line, "key_name", keyname, sizeof(keyname))) {
        if (strcmp(keyname, "escape") == 0 || strcmp(keyname, "esc") == 0) kcode = HNP_KEY_ESCAPE;
        else if (strcmp(keyname, "tab") == 0) kcode = HNP_KEY_TAB;
        else if (strcmp(keyname, "enter") == 0 || strcmp(keyname, "return") == 0) kcode = HNP_KEY_RETURN;
        else if (strcmp(keyname, "space") == 0) kcode = HNP_KEY_SPACE;
        else if (strcmp(keyname, "backspace") == 0) kcode = HNP_KEY_BACKSPACE;
        else if (strcmp(keyname, "up") == 0) kcode = HNP_KEY_UP;
        else if (strcmp(keyname, "down") == 0) kcode = HNP_KEY_DOWN;
        else if (strcmp(keyname, "left") == 0) kcode = HNP_KEY_LEFT;
        else if (strcmp(keyname, "right") == 0) kcode = HNP_KEY_RIGHT;
        else if (strcmp(keyname, "home") == 0) kcode = HNP_KEY_HOME;
        else if (strcmp(keyname, "end") == 0) kcode = HNP_KEY_END;
        else if (strcmp(keyname, "delete") == 0 || strcmp(keyname, "del") == 0) kcode = HNP_KEY_DELETE;
        else if (strlen(keyname) == 1) kcode = HNP_KEY_PRINTABLE;
      }
      if (kcode <= 0) {
        daemon_respond("{\"ok\":false,\"error\":\"event key: provide numeric key or key_name\"}");
        return;
      }
      ev.kind = strcmp(kind, "keyup") == 0 ? HN_EV_KEY_UP : HN_EV_KEY_DOWN;
      ev.key = kcode;
      char ktxt[64] = {0};
      if (json_field_str(line, "text", ktxt, sizeof(ktxt)) && ktxt[0]) {
        snprintf((char *)ev.text, sizeof(ev.text), "%s", ktxt);
        ev.text_len = (int32_t)strlen((char *)ev.text);
      } else if (keyname && strlen(keyname) == 1) {
        char c = (char)keyname[0];
        if (c >= 'A' && c <= 'Z') c = (char)(c + 32);
        ev.text[0] = (uint8_t)c; ev.text[1] = 0; ev.text_len = 1;
      }
      double mods = 0; json_field_num(line, "mods", &mods);
      ev.mods = (int32_t)mods;
      ok = evq_push(st, &ev);
    } else {
      daemon_respond("{\"ok\":false,\"error\":\"event: kind not supported (move/down/up/click/scroll/text/key)\"}");
      return;
    }
    if (!ok) {
      daemon_respond("{\"ok\":false,\"error\":\"event queue full\"}");
    } else {
      /* Ack only after guest drains all queued events pushed by this op, so subsequent
       * eval/text/shot observes post-event DOM. Works for both click (2 events) and single events. */
      st->pending_event_acks = st->evq.count;
      if (st->pending_event_acks <= 0) {
        st->pending_event_acks = 0;
        daemon_respond("{\"ok\":true}");
      }
    }
  } else if (strcmp(op, "shot") == 0) {
    char path[1024] = {0};
    if (!json_field_str(line, "path", path, sizeof(path)) || !path[0]) {
      daemon_respond("{\"ok\":false,\"error\":\"shot: missing path\"}");
      return;
    }
    if (!st->frame || st->frame_w <= 0 || st->frame_h <= 0) {
      daemon_respond("{\"ok\":false,\"error\":\"shot: no frame presented yet\"}");
      return;
    }
    int64_t now = elapsed_ms(st);
    /* If an event was just popped (still being processed / dirty not painted yet), defer writing
     * until after the next frame.present (or 200ms fallback) so shot reflects post-event UI. */
    if (st->evq.count > 0 || (st->last_ev_pop_ms > 0 && now - st->last_ev_pop_ms < 30)) {
      if (st->shot_waiting) {
        daemon_respond("{\"ok\":false,\"error\":\"shot already pending\"}");
        return;
      }
      snprintf(st->shot_path, sizeof(st->shot_path), "%s", path);
      st->shot_waiting = true;
      st->shot_wait_start = now;
      return;
    }
    char err[256] = {0};
    bool ok = str_ends_with_ci(path, ".ppm")
                  ? write_ppm(path, st->frame_w, st->frame_h, st->frame, err, sizeof(err))
                  : write_png(path, st->frame_w, st->frame_h, st->frame, err, sizeof(err));
    char buf[1200];
    if (ok) snprintf(buf, sizeof(buf), "{\"ok\":true,\"path\":\"%s\",\"w\":%d,\"h\":%d}", path, st->frame_w, st->frame_h);
    else snprintf(buf, sizeof(buf), "{\"ok\":false,\"error\":\"shot failed: %s\"}", err);
    daemon_respond(buf);
  } else if (strcmp(op, "poll_actions") == 0) {
    drain_actions_respond();
  } else if (strcmp(op, "applets") == 0) {
    daemon_respond("{\"ok\":true,\"applets\":[],\"note\":\"M3 subset: no light-app slots\"}");
  } else if (strcmp(op, "dump") == 0) {
    if (!st->dump_set) {
      daemon_respond("{\"ok\":false,\"error\":\"dump: no paint yet\"}");
      return;
    }
    char buf[128];
    snprintf(buf, sizeof(buf), "{\"ok\":true,\"cmds\":%d}", st->dump_cmds);
    daemon_respond(buf);
  } else if (strcmp(op, "eval") == 0) {
    char js[1024] = {0};
    if (!json_field_str(line, "js", js, sizeof(js)) || !js[0]) {
      daemon_respond("{\"ok\":false,\"error\":\"eval: missing js\"}");
      return;
    }
    char val[512] = {0};
    bool handled = true;
    if (strcmp(js, "document.title") == 0) {
      snprintf(val, sizeof(val), "%s", st->dom_title ? st->dom_title : "");
    } else if (strcmp(js, "document.body.textContent") == 0) {
      if (st->dom_text && strncmp(st->dom_text, "body\t", 5) == 0) {
        const char *nl = strchr(st->dom_text, '\n');
        size_t ll = nl ? (size_t)(nl - st->dom_text) : strlen(st->dom_text);
        if (ll > 5) ll -= 5;
        if (ll >= sizeof(val)) ll = sizeof(val) - 1;
        memcpy(val, st->dom_text + 5, ll);
        val[ll] = 0;
      }
    } else if (strncmp(js, "document.getElementById(", 24) == 0) {
      const char *q = js + 24;
      char quote = *q;
      if (quote == '"' || quote == '\'') {
        q++;
        const char *endq = strchr(q, quote);
        char id[128] = {0};
        if (endq) {
          size_t il = (size_t)(endq - q);
          if (il >= sizeof(id)) il = sizeof(id) - 1;
          memcpy(id, q, il);
          id[il] = 0;
        }
        const char *tc = endq ? strstr(endq, ".textContent") : NULL;
        const char *ck = endq ? strstr(endq, ".checked") : NULL;
        const char *vl = endq ? strstr(endq, ".value") : NULL;
        const char *snap = tc ? st->dom_text : ((vl || ck) ? st->dom_values : NULL);
        if (id[0] && (tc || vl || ck) && snap) {
          size_t el = strlen(id);
          const char *p = snap;
          while (*p) {
            const char *nl = strchr(p, '\n');
            size_t ll = nl ? (size_t)(nl - p) : strlen(p);
            if (ll >= el + 1 && strncmp(p, id, el) == 0 && p[el] == '\t') {
              const char *val_start = p + el + 1;
              const char *end_val = val_start;
              while (end_val < p + ll && *end_val != '\t') end_val++;
              size_t tl = (size_t)(end_val - val_start);
              if (ck) {
                // checked column is after value
                if (end_val < p + ll && *end_val == '\t') {
                  char cv = end_val[1];
                  snprintf(val, sizeof(val), "%s", cv == '1' ? "true" : "false");
                } else {
                  snprintf(val, sizeof(val), "false");
                }
              } else {
                if (tl >= sizeof(val)) tl = sizeof(val) - 1;
                memcpy(val, val_start, tl);
                val[tl] = 0;
              }
              break;
            }
            if (!nl) break;
            p = nl + 1;
          }
        } else {
          handled = false;
        }
      } else {
        handled = false;
      }
    } else {
      handled = false;
    }
    if (!handled && !eval_expression(js, val, sizeof(val))) {
      daemon_respond("{\"ok\":false,\"error\":\"eval: unsupported expression (M3 subset: arithmetic/strings/comparisons)\"}");
      return;
    }
    char esc[1024];
    json_escape_into(val, esc, sizeof(esc));
    char resp[1200];
    snprintf(resp, sizeof(resp), "{\"ok\":true,\"value\":\"%s\"}", esc);
    daemon_respond(resp);
  } else if (strcmp(op, "stats") == 0) {
    char buf[512];
    int32_t wx = -1, wy = -1;
    if (st->win_open) hn_window_get_position(&wx, &wy);
    snprintf(buf, sizeof(buf),
             "{\"ok\":true,\"sys_requests\":%d,\"sys_denied\":%d,\"net_requests\":%d,\"net_denied\":%d,\"policy\":\"%s\",\"caret_x\":%d,\"caret_y\":%d,\"caret_h\":%d,\"win_x\":%d,\"win_y\":%d,\"win_alpha\":%d,\"dock_policy\":%d}",
             st->sys_requests, st->sys_denied, st->net_requests, st->net_denied,
             sys_policy_mode == 1 ? "allow_all" : (sys_policy_mode == 0 ? "deny_all" : "list"),
             st->ime_caret_set ? st->ime_caret_x : -1, st->ime_caret_set ? st->ime_caret_y : -1,
             st->ime_caret_set ? st->ime_caret_h : 0, wx, wy, (int)(hn_window_get_alpha() * 100.0 + 0.5), hn_window_dock_policy());
    daemon_respond(buf);
  } else if (strcmp(op, "dom") == 0) {
    if (!st->dom_outline) {
      daemon_respond("{\"ok\":false,\"error\":\"dom: no DOM outline published yet\"}");
      return;
    }
    // C99 口径：{"dom":[...]} 数组（每行 tag#id）
    static char resp[300000];
    size_t used = (size_t)snprintf(resp, sizeof(resp), "{\"ok\":true,\"dom\":[");
    const char *p = st->dom_outline;
    int first = 1;
    while (*p && used + 600 < sizeof(resp)) {
      const char *nl = strchr(p, '\n');
      size_t ll = nl ? (size_t)(nl - p) : strlen(p);
      char line[256];
      if (ll >= sizeof(line)) ll = sizeof(line) - 1;
      memcpy(line, p, ll);
      line[ll] = 0;
      char esc[512];
      json_escape_into(line, esc, sizeof(esc));
      used += (size_t)snprintf(resp + used, sizeof(resp) - used, "%s\"%s\"", first ? "" : ",", esc);
      first = 0;
      if (!nl) break;
      p = nl + 1;
    }
    snprintf(resp + used, sizeof(resp) - used, "]}");
    daemon_respond(resp);
  } else if (strcmp(op, "text") == 0) {
    char elem[128] = {0};
    json_field_str(line, "element", elem, sizeof(elem));
    if (!st->dom_text) {
      daemon_respond("{\"ok\":false,\"error\":\"text: no DOM text published yet\"}");
      return;
    }
    const char *found = NULL;
    if (!elem[0]) {
      found = st->dom_text; // 无 element：返回整份快照（id\ttext 行）
    } else {
      size_t el = strlen(elem);
      const char *p = st->dom_text;
      while (*p) {
        const char *nl = strchr(p, '\n');
        size_t ll = nl ? (size_t)(nl - p) : strlen(p);
        if (ll > el && strncmp(p, elem, el) == 0 && p[el] == '\t') {
          found = p + el + 1;
          if (nl) {
            static char tmp[65536];
            size_t tl = ll - el - 1;
            if (tl >= sizeof(tmp)) tl = sizeof(tmp) - 1;
            memcpy(tmp, found, tl);
            tmp[tl] = 0;
            found = tmp;
          }
          break;
        }
        if (!nl) break;
        p = nl + 1;
      }
    }
    if (!found) {
      daemon_respond("{\"ok\":false,\"error\":\"text: element not found\"}");
      return;
    }
    static char esc[131072];
    json_escape_into(found, esc, sizeof(esc));
    static char resp[140000];
    snprintf(resp, sizeof(resp), "{\"ok\":true,\"text\":\"%s\"}", esc);
    daemon_respond(resp);
  } else if (strcmp(op, "reload") == 0) {
    /* In-place hot reload: read new page first; only mutate host state if read succeeded.
     * Guest acks asynchronously after re-parsing + re-painting in the same window/process. */
    char path[PATH_MAX] = {0};
    char css_path[PATH_MAX] = {0};
    if (!json_field_str(line, "path", path, sizeof(path)) || !path[0]) {
      daemon_respond("{\"ok\":false,\"error\":\"reload: missing path\"}");
      return;
    }
    if (st->reload_pending) {
      daemon_respond("{\"ok\":false,\"error\":\"reload already in progress\"}");
      return;
    }
    if (!json_field_str(line, "css_path", css_path, sizeof(css_path))) css_path[0] = 0;
    uint8_t *ndata = NULL;
    size_t nlen = 0;
    char rerr[256] = {0};
    if (!read_entire_file(path, &ndata, &nlen, rerr, sizeof(rerr)) || nlen > (size_t)INT32_MAX) {
      char buf[512];
      snprintf(buf, sizeof(buf), "{\"ok\":false,\"error\":\"reload read failed: %s\"}", rerr);
      daemon_respond(buf);
      free(ndata);
      return;
    }
    free(st->page);
    st->page = ndata;
    st->page_len = nlen;
    st->page_fnv = fnv1a64(ndata, nlen);
    manifest_policy_load((const char *)ndata);
    free(st->owned_page_path);
    st->owned_page_path = strdup(path);
    st->sidecar_loaded = false;
    free(st->sidecar);
    st->sidecar = NULL;
    st->sidecar_len = 0;
    if (css_path[0]) {
      free(st->owned_extra_css);
      st->owned_extra_css = strdup(css_path);
      st->extra_css_path = st->owned_extra_css;
    }
    st->reload_pending = true;
    hn_event_t ev;
    memset(&ev, 0, sizeof(ev));
    ev.kind = 11; /* EV_RELOAD */
    double keep_v = 1; json_field_num(line, "preserve_values", &keep_v);
    ev.key = keep_v == 0 ? 0 : 1;
    if (!evq_push(st, &ev)) {
      st->reload_pending = false;
      daemon_respond("{\"ok\":false,\"error\":\"event queue full\"}");
    }
  } else if (strcmp(op, "close") == 0) {
    st->exit_requested = true;
    if (st->win_open) {
      int32_t wx = 0, wy = 0;
      if (hn_window_get_position(&wx, &wy)) geom_save(st->geom_key, wx, wy);
      hn_window_close();
      st->win_open = false;
    }
    daemon_respond("{\"ok\":true}");
  } else {
    daemon_respond("{\"ok\":false,\"error\":\"daemon M3 subset supports only ping/event/shot/close (start host with --page)\"}");
  }
}

static void daemon_process_buffered(hn_host_t *st) {
  for (;;) {
    char *nl = memchr(st->daemon_buf, '\n', st->daemon_len);
    if (!nl) break;
    size_t n = (size_t)(nl - st->daemon_buf);
    size_t off = n + 1;
    if (n > 0 && st->daemon_buf[n - 1] == '\r') n--;
    char line[4096];
    size_t cp = n < sizeof(line) - 1 ? n : sizeof(line) - 1;
    memcpy(line, st->daemon_buf, cp);
    line[cp] = 0;
    memmove(st->daemon_buf, st->daemon_buf + off, st->daemon_len - off);
    st->daemon_len -= off;
    daemon_handle_line(st, line);
    if (st->exit_requested) return;
  }
}

static void daemon_poll(hn_host_t *st, int wait_ms) {
  int64_t deadline = elapsed_ms(st) + (wait_ms > 0 ? wait_ms : 0);
  for (;;) {
    if (st->win_open) {
      hn_window_pump(1);
      if (st->win_close_requested || st->evq.count > 0) return;
    }
    if (st->exit_requested || st->evq.count > 0) return;
    int64_t remain = deadline - elapsed_ms(st);
    if (remain < 0) remain = 0;
    if (wait_ms <= 0 && remain <= 0) {
      // 非阻塞：仅当有数据可读时处理
      struct pollfd pfd = {.fd = 0, .events = POLLIN};
      int pr = poll(&pfd, 1, 0);
      if (pr > 0 && (pfd.revents & (POLLIN | POLLHUP))) {
        char tmp[4096];
        ssize_t n = read(0, tmp, sizeof(tmp));
        if (n > 0) {
          if (st->daemon_len + (size_t)n > sizeof(st->daemon_buf))
            n = (ssize_t)(sizeof(st->daemon_buf) - st->daemon_len);
          memcpy(st->daemon_buf + st->daemon_len, tmp, (size_t)n);
          st->daemon_len += (size_t)n;
          daemon_process_buffered(st);
        } else if (n == 0) {
          st->daemon_eof = true;
          st->exit_requested = true;
        }
      }
      return;
    }
    int slice = remain > 12 ? 12 : (int)remain;
    struct pollfd pfd = {.fd = 0, .events = POLLIN};
    int pr = poll(&pfd, 1, slice);
    if (pr > 0 && (pfd.revents & (POLLIN | POLLHUP))) {
      char tmp[4096];
      ssize_t n = read(0, tmp, sizeof(tmp));
      if (n > 0) {
        if (st->daemon_len + (size_t)n > sizeof(st->daemon_buf))
          n = (ssize_t)(sizeof(st->daemon_buf) - st->daemon_len);
        memcpy(st->daemon_buf + st->daemon_len, tmp, (size_t)n);
        st->daemon_len += (size_t)n;
        daemon_process_buffered(st);
        if (st->exit_requested || st->evq.count > 0) return;
      } else if (n == 0) {
        st->daemon_eof = true;
        st->exit_requested = true;
        return;
      }
    }
    if (elapsed_ms(st) >= deadline) return;
  }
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
    } else if (strcmp(cmd, "ime") == 0 || strcmp(cmd, "commit") == 0) {
      /* Script commands for IME probe: `ime <text>` updates composition, `commit <text>` inserts text, `ime-end` unmarks. */
      if (nt != 2) {
        snprintf(msg, sizeof(msg), "%s expects: %s <text>", cmd, cmd);
      } else {
        size_t tl = strlen(tok[1]);
        if (tl > HN_EVENT_TEXT_MAX) tl = HN_EVENT_TEXT_MAX;
        memcpy(ev.text, tok[1], tl); ev.text_len = (int32_t)tl;
        ev.kind = 12;
        ev.key = strcmp(cmd, "commit") == 0 ? 1 : 0;
        script_add(st, HN_SCRIPT_EVENT, &ev);
      }
    } else if (strcmp(cmd, "ime-end") == 0) {
      ev.kind = 12; ev.key = 2; ev.text_len = 0;
      script_add(st, HN_SCRIPT_EVENT, &ev);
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
    if (st->daemon) daemon_poll(st, 0);
    if (st->daemon && st->win_open) hn_window_pump(1);
    refresh_epoch_deadline(st);
    flush_pending_shot(st, true);
    int64_t now = elapsed_ms(st);
    if (st->win_open && st->geom_key[0] && now - st->geom_last_check_ms >= 500) {
      st->geom_last_check_ms = now;
      int32_t cx = 0, cy = 0;
      if (hn_window_get_position(&cx, &cy) && (cx != st->geom_last_x || cy != st->geom_last_y)) {
        st->geom_last_x = cx; st->geom_last_y = cy;
        geom_save(st->geom_key, cx, cy);
      }
    }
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
    if (st->pending_event_acks > 0 && st->evq.count == 0) {
      st->pending_event_acks = 0;
      daemon_respond("{\"ok\":true}");
      if (st->exit_requested) { st->next_exits++; return -1; }
    }
    hn_event_t ev;
    if (evq_pop(st, &ev)) {
      st->last_ev_pop_ms = elapsed_ms(st);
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
      refresh_epoch_deadline(st);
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
    if (st->daemon) {
      daemon_poll(st, (int)wait);
      if (st->win_open && st->evq.count == 0) hn_window_pump(1);
      continue;
    } else if (st->win_open) {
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
  int rc;
  if (strcmp(name, "@default-400") == 0 || strcmp(name, "@default-700") == 0) {
    rc = resolve_builtin_font(strcmp(name, "@default-400") == 0 ? "NotoSansSC-Regular.ttf" : "NotoSansSC-Bold.ttf",
                              resolved, sizeof(resolved)) ? HN_OK : HN_ERR_NOT_FOUND;
  } else {
    rc = resolve_asset(st, name, resolved, sizeof(resolved));
  }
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
  st->frame_fnv_stale = true;
  st->frame_count++;
  st->present_copy_ms += ns_to_ms(now_ns() - t0);
  st->present_bytes_total += need;
  if (st->win_open) {
    st->win_present_calls++;
    int64_t wpt0 = now_ns();
    int wr = hn_window_present(w, h, st->frame);
    st->win_present_ms_total += (double)(now_ns() - wpt0) / 1000000.0;
    st->win_present_timed++;
    if (wr != 0) {
      st->win_present_errors++;
      fprintf(stderr, "[hn:os] frame.present: window present failed\n");
      results[0].of.i32 = HN_ERR_IO;
      st->last_present_rc = HN_ERR_IO;
      st->present_errors++;
      return NULL;
    }
  }
  flush_pending_shot(st, false);
  if (st->frame_count == 1 || st->verbose) {
    st->frame_fnv = fnv1a64(st->frame, (size_t)need);
    st->frame_fnv_stale = false;
    fprintf(stderr,
            "[hn:os] frame.present #%d: %dx%d rgba=%llu bytes fnv=0x%016llx -> "
            "accepted\n",
            st->frame_count, w, h, (unsigned long long)need,
            (unsigned long long)st->frame_fnv);
  } else {
    fprintf(stderr, "[hn:os] frame.present #%d: %dx%d rgba=%llu bytes -> accepted\n",
            st->frame_count, w, h, (unsigned long long)need);
  }
  results[0].of.i32 = HN_OK;
  return NULL;

done:
  st->last_present_rc = results[0].of.i32;
  st->present_errors++;
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* hn:os/time.now_ms                                                         */

/* ---- Resource & execution limits (store memory limiter + epoch interruption) ---- */

static void refresh_epoch_deadline(hn_host_t *st) {
  if (st->wasm_ctx && st->exec_budget_ms > 0) {
    uint64_t ticks = (uint64_t)(st->exec_budget_ms / 50);
    if (ticks == 0) ticks = 1;
    wasmtime_context_set_epoch_deadline(st->wasm_ctx, ticks);
  }
}

static void *epoch_ticker_main(void *arg) {
  hn_host_t *st = (hn_host_t *)arg;
  while (!st->epoch_stop) {
    sleep_ms(50);
    if (!st->epoch_stop && st->engine_ref) wasmtime_engine_increment_epoch(st->engine_ref);
  }
  return NULL;
}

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
    if (st->daemon) {
      daemon_poll(st, (int)wait);
    } else if (wait > 0) {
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

static void mkdir_p(const char *path) {
  char tmp[PATH_MAX]; snprintf(tmp, sizeof(tmp), "%s", path);
  for (char *p = tmp + 1; *p; p++) {
    if (*p == '/') { *p = 0; mkdir(tmp, 0700); *p = '/'; }
  }
  mkdir(tmp, 0700);
}

static void geom_file_path(const char *key, char *out, size_t cap) {
  const char *home = getenv("HOME"); if (!home) home = "/tmp";
  uint64_t h = 1469598103934665603ULL;
  for (const unsigned char *p = (const unsigned char *)key; *p; p++) { h ^= *p; h *= 1099511628211ULL; }
  snprintf(out, cap, "%s/.html-native/geometry/%016llx.json", home, (unsigned long long)h);
}

static bool geom_load(const char *key, int32_t *ox, int32_t *oy) {
  char path[PATH_MAX]; geom_file_path(key, path, sizeof(path));
  FILE *f = fopen(path, "rb"); if (!f) return false;
  char buf[512]; size_t n = fread(buf, 1, sizeof(buf) - 1, f); fclose(f); buf[n] = 0;
  double x = 0, y = 0;
  if (!json_field_num(buf, "x", &x) || !json_field_num(buf, "y", &y)) return false;
  *ox = (int32_t)x; *oy = (int32_t)y;
  return true;
}

static void geom_save(const char *key, int32_t x, int32_t y) {
  if (!key[0] || x < -10000 || y < -10000) return;
  char path[PATH_MAX], dir[PATH_MAX], tmp[PATH_MAX];
  geom_file_path(key, path, sizeof(path));
  snprintf(dir, sizeof(dir), "%s", path);
  char *sl = strrchr(dir, '/'); if (sl) *sl = 0;
  mkdir_p(dir);
  snprintf(tmp, sizeof(tmp), "%s.tmp", path);
  FILE *f = fopen(tmp, "wb"); if (!f) return;
  fprintf(f, "{\"x\":%d,\"y\":%d}\n", x, y);
  fclose(f);
  rename(tmp, path);
}
/* POSIX ERE full-match for HTML input pattern / A2UI validationRegexp (supports \d, \w, \s shorthands). */
static wasm_trap_t *cb_util_regex_match(void *env, wasmtime_caller_t *caller,
                                        const wasmtime_val_t *args, size_t nargs,
                                        wasmtime_val_t *results, size_t nresults) {
  (void)env; (void)nargs; (void)nresults;
  uint8_t *base = NULL; size_t mem_size = 0;
  results[0].kind = WASM_I32; results[0].of.i32 = -1;
  if (!caller_memory(caller, &base, &mem_size)) return trap_from_msg("regex_match: no memory");
  int32_t pp = args[0].of.i32, pl = args[1].of.i32, tp = args[2].of.i32, tl = args[3].of.i32;
  if (pl < 0 || pl > 4096 || tl < 0 || tl > 65536 || pp < 0 || tp < 0 ||
      !range_ok(mem_size, pp, pl) || !range_ok(mem_size, tp, tl)) return NULL;
  char raw_pat[4096]; memcpy(raw_pat, base + pp, (size_t)pl); raw_pat[pl] = 0;
  char text[65536]; memcpy(text, base + tp, (size_t)tl); text[tl] = 0;
  /* Expand common JS shorthand escapes and anchor with ^(...) $ */
  char exp[8192]; size_t ei = 0;
  exp[ei++] = '^'; exp[ei++] = '(';
  for (const char *p = raw_pat; *p && ei + 16 < sizeof(exp); p++) {
    if (*p == '\\' && p[1]) {
      char n = p[1];
      if (n == 'd') { memcpy(exp + ei, "[0-9]", 5); ei += 5; p++; continue; }
      if (n == 'w') { memcpy(exp + ei, "[A-Za-z0-9_]", 11); ei += 11; p++; continue; }
      if (n == 's') { memcpy(exp + ei, "[ \t\r\n]", 10); ei += 10; p++; continue; }
      exp[ei++] = '\\'; exp[ei++] = *++p; continue;
    }
    exp[ei++] = *p;
  }
  exp[ei++] = ')'; exp[ei++] = '$'; exp[ei] = 0;
  regex_t re;
  int rc = regcomp(&re, exp, REG_EXTENDED | REG_NOSUB);
  if (rc != 0) { results[0].of.i32 = -1; return NULL; }
  int m = regexec(&re, text, 0, NULL, 0);
  regfree(&re);
  results[0].of.i32 = (m == 0) ? 1 : 0;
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
  /* Geometry memory: explicit HN_WINDOW_POS env > saved file (when page didn't specify @x,y) > page @x,y > center. */
  const char *key_src = st->page_path ? st->page_path : title;
  snprintf(st->geom_key, sizeof(st->geom_key), "%s", key_src ? key_src : "default");
  const char *hp_env = getenv("HN_WINDOW_POS");
  const char *hrev = getenv("HN_REVEAL");
  if (hrev && strcmp(hrev, "none") == 0) flags |= 0x100;
  else if (hrev && (strcmp(hrev, "fade") == 0 || strcmp(hrev, "paint") == 0)) flags &= ~0x100;
  int have_pos_env = false;
  if (hp_env && *hp_env) {
    int hx = 0, hy = 0;
    if (sscanf(hp_env, "%d,%d", &hx, &hy) == 2) { x = hx; y = hy; have_pos_env = true; st->geom_last_x = x; st->geom_last_y = y; }
  }
  if (!have_pos_env && (x == -32768 || y == -32768)) {
    int32_t gx = 0, gy = 0;
    if (geom_load(st->geom_key, &gx, &gy)) {
      x = gx; y = gy;
      fprintf(stderr, "[hn:os] geometry: restored position x=%d y=%d\n", x, y);
    }
  }
  st->geom_last_x = x; st->geom_last_y = y;
  st->geom_last_check_ms = elapsed_ms(st);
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

static wasm_trap_t *cb_window_caret_rect(void *env, wasmtime_caller_t *caller,
                                         const wasmtime_val_t *args, size_t nargs,
                                         wasmtime_val_t *results, size_t nresults) {
  (void)caller; (void)nargs; (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t x = args[0].of.i32, y = args[1].of.i32, w = args[2].of.i32, h = args[3].of.i32;
  if (x != st->ime_caret_x || y != st->ime_caret_y || w != st->ime_caret_w || h != st->ime_caret_h || !st->ime_caret_set) {
    st->ime_caret_x = x; st->ime_caret_y = y; st->ime_caret_w = w; st->ime_caret_h = h;
    st->ime_caret_set = true;
    hn_window_set_ime_caret(x, y, w, h);
  }
  results[0].kind = WASM_I32; results[0].of.i32 = 0;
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
    int32_t wx = 0, wy = 0;
    if (hn_window_get_position(&wx, &wy)) geom_save(st->geom_key, wx, wy);
    hn_window_close();
    st->win_open = false;
  }
  st->exit_requested = true;
  return NULL;
}

static wasm_trap_t *cb_app_reload_ack(void *env, wasmtime_caller_t *caller,
                                      const wasmtime_val_t *args, size_t nargs,
                                      wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  bool ok = args[0].of.i32 != 0;
  if (st->reload_pending) {
    st->reload_pending = false;
    daemon_respond(ok ? "{\"ok\":true,\"reloaded\":true,\"in_place\":true}"
                      : "{\"ok\":false,\"error\":\"guest reload failed\"}");
  }
  results[0].kind = WASM_I32;
  results[0].of.i32 = 0;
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
    const char *eff_page = st->owned_page_path ? st->owned_page_path : st->page_path;
    if (eff_page) {
      char css_path[PATH_MAX];
      snprintf(css_path, sizeof(css_path), "%s", eff_page);
      char *slash = strrchr(css_path, '/');
      char *dot = strrchr(slash ? slash + 1 : css_path, '.');
      if (dot) {
        *dot = 0;
        snprintf(css_path, sizeof(css_path), "%s.css", css_path);
      } else {
        snprintf(css_path, sizeof(css_path), "%s.css", eff_page);
      }
      uint8_t *data = NULL;
      size_t len = 0;
      char err2[256];
      if (read_entire_file(css_path, &data, &len, err2, sizeof(err2))) {
        st->sidecar = data;
        st->sidecar_len = len;
      }
    }
    if (st->extra_css_path) {
      uint8_t *edata = NULL;
      size_t elen = 0;
      char err3[256];
      if (read_entire_file(st->extra_css_path, &edata, &elen, err3, sizeof(err3))) {
        if (st->sidecar) {
          uint8_t *comb = (uint8_t *)malloc(st->sidecar_len + 1 + elen);
          if (comb) {
            memcpy(comb, st->sidecar, st->sidecar_len);
            comb[st->sidecar_len] = '\n';
            memcpy(comb + st->sidecar_len + 1, edata, elen);
            free(st->sidecar);
            free(edata);
            st->sidecar = comb;
            st->sidecar_len = st->sidecar_len + 1 + elen;
          } else {
            free(edata);
          }
        } else {
          st->sidecar = edata;
          st->sidecar_len = elen;
        }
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
/* M3: hn:os/system (sys:// local bridge, aligned with rt/hn_sys.c)          */

typedef struct {
  char key[HN_STORE_KEY_MAX];
  char value[HN_STORE_VAL_MAX];
} hn_store_entry_t;

/* Process key/value store; persisted as JSON at ~/.html-native/store/default.json
 * (C99 store namespace "default"; M3 首版同格式的转义安全实现)。 */
static hn_store_entry_t sys_store[HN_STORE_MAX_ENTRIES];
static int sys_store_count = 0;
/* A2UI/declarative action outbox (in-memory per host instance; drained via daemon op poll_actions). */
#define HN_ACTION_Q_MAX 64
static char *action_q[HN_ACTION_Q_MAX];
static int action_q_n = 0;

static void drain_actions_respond(void) {
  static char abuf[262144];
  size_t u = (size_t)snprintf(abuf, sizeof(abuf), "{\"ok\":true,\"actions\":[");
  for (int i = 0; i < action_q_n && u + 10240 < sizeof(abuf); i++) {
    int n = snprintf(abuf + u, sizeof(abuf) - u, "%s%s", i ? "," : "", action_q[i] ? action_q[i] : "{}");
    if (n > 0) u += (size_t)n;
    free(action_q[i]);
  }
  action_q_n = 0;
  snprintf(abuf + u, sizeof(abuf) - u, "]}");
  daemon_respond(abuf);
}

static void action_q_push(const char *entry_json) {
  if (action_q_n >= HN_ACTION_Q_MAX) return; /* drop oldest-free (keep cap bounded) */
  action_q[action_q_n++] = strdup(entry_json);
}


/* M3 host-side sys:// policy.
 * Base policy (host CLI --sys-policy / env HN_SYS_POLICY; default allow all for C99
 * compat) cannot be widened by the guest. Guest set_policy (engine manifest) can
 * only narrow it (intersection). Effective policy: 0=deny all, 1=allow all, 2=list. */
static int sys_base_mode = 1;
static char sys_base_routes[16][32];
static int sys_base_n = 0;
static int sys_policy_mode = 0;
static char sys_policy_routes[16][32];
static int sys_policy_n = 0;

static bool sys_route_match(const char *route, const char *a) {
  size_t al = strlen(a);
  if (strcmp(a, "*") == 0) return true;
  return strncmp(route, a, al) == 0 && (route[al] == 0 || route[al] == '/' || route[al] == '?');
}

/* Host-enforced manifest capability policy (independent of guest set_policy FFI).
 * Parsed directly from page <meta> tags by host so guest cannot widen it via hn:os calls. */
static int m_sys_mode = 1; /* 0 deny, 1 all, 2 list */
static char m_sys_routes[16][32];
static int m_sys_n = 0;
static bool m_kv_deny = false;
static bool m_clip_deny = false;
static bool m_notify_deny = false;

static void trim_inplace(char *s) {
  while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') memmove(s, s + 1, strlen(s));
  size_t n = strlen(s);
  while (n > 0 && (s[n - 1] == ' ' || s[n - 1] == '\t' || s[n - 1] == '\n' || s[n - 1] == '\r')) s[--n] = 0;
}

static bool meta_content_for(const char *html, const char *meta_name, char *out, size_t cap) {
  out[0] = 0;
  const char *p = html;
  while ((p = strstr(p, "<meta")) != NULL) {
    const char *end = strchr(p, '>');
    if (!end) break;
    char tag[1024];
    size_t tl = (size_t)(end - p);
    if (tl >= sizeof(tag)) tl = sizeof(tag) - 1;
    memcpy(tag, p, tl);
    tag[tl] = 0;
    char nbuf[128] = {0}, cbuf[512] = {0};
    json_field_str(tag, "name", nbuf, sizeof(nbuf)); /* JSON parser needs quotes: also support HTML attrs below */
    /* HTML attribute scan for name= and content= (single or double quotes) */
    const char *get_attr = tag;
    nbuf[0] = 0; cbuf[0] = 0;
    for (const char *q = tag; *q; q++) {
      bool is_name = strncmp(q, "name=", 5) == 0;
      bool is_content = strncmp(q, "content=", 8) == 0;
      if (is_name || is_content) {
        const char *v = q + (is_name ? 5 : 8);
        if (*v != '"' && *v != '\'') continue;
        char qc = *v++;
        char tmp[512] = {0};
        size_t i = 0;
        while (*v && *v != qc && i < sizeof(tmp) - 1) tmp[i++] = *v++;
        tmp[i] = 0;
        if (is_name) snprintf(nbuf, sizeof(nbuf), "%s", tmp);
        else snprintf(cbuf, sizeof(cbuf), "%s", tmp);
      }
    }
    (void)get_attr;
    if (strcmp(nbuf, meta_name) == 0) {
      snprintf(out, cap, "%s", cbuf);
      return true;
    }
    p = end + 1;
  }
  return false;
}

static void manifest_policy_load(const char *html) {
  m_sys_mode = 1; m_sys_n = 0;
  m_kv_deny = false; m_clip_deny = false; m_notify_deny = false;
  if (!html) return;
  char v[512];
  if (meta_content_for(html, "hn-system", v, sizeof(v))) {
    trim_inplace(v);
    for (char *p = v; *p; p++) *p = (char)tolower((unsigned char)*p);
    if (strcmp(v, "deny") == 0 || strcmp(v, "none") == 0 || strcmp(v, "") == 0) {
      m_sys_mode = 0;
    } else if (strcmp(v, "*") == 0) {
      m_sys_mode = 1;
    } else {
      sys_parse_list(v, m_sys_routes, &m_sys_n);
      m_sys_mode = m_sys_n > 0 ? 2 : 0;
    }
  }
  if (meta_content_for(html, "hn-kv", v, sizeof(v))) {
    trim_inplace(v);
    m_kv_deny = (strcasecmp(v, "deny") == 0 || strcasecmp(v, "none") == 0);
  }
  if (meta_content_for(html, "hn-clipboard", v, sizeof(v))) {
    trim_inplace(v);
    m_clip_deny = (strcasecmp(v, "deny") == 0 || strcasecmp(v, "none") == 0);
  }
  if (meta_content_for(html, "hn-notify", v, sizeof(v))) {
    trim_inplace(v);
    m_notify_deny = (strcasecmp(v, "deny") == 0 || strcasecmp(v, "none") == 0);
  }
}

/* Returns NULL if allowed, else static reason string ("manifest hn-kv" etc.). */
static const char *manifest_policy_deny_reason(const char *route) {
  if (m_kv_deny && (strncmp(route, "store", 5) == 0)) return "manifest hn-kv";
  if (m_clip_deny && (strncmp(route, "clipboard", 9) == 0)) return "manifest hn-clipboard";
  if (m_notify_deny && (strncmp(route, "notify", 6) == 0)) return "manifest hn-notify";
  if (m_sys_mode == 1) return NULL;
  if (m_sys_mode == 0) return "manifest hn-system";
  for (int i = 0; i < m_sys_n; i++) {
    const char *a = m_sys_routes[i];
    size_t al = strlen(a);
    if (strncmp(route, a, al) == 0 && (route[al] == 0 || route[al] == '/' || route[al] == '?')) {
      return NULL;
    }
  }
  return "manifest hn-system";
}

static bool sys_policy_allows(const char *route) {
  if (sys_policy_mode == 1) return true;
  if (sys_policy_mode == 0) return false;
  for (int i = 0; i < sys_policy_n; i++) {
    if (sys_route_match(route, sys_policy_routes[i])) return true;
  }
  return false;
}

static void sys_parse_list(const char *spec, char out[16][32], int *out_n) {
  *out_n = 0;
  char buf[1024];
  snprintf(buf, sizeof(buf), "%s", spec ? spec : "");
  char *save = NULL;
  for (char *tok = strtok_r(buf, ",", &save); tok; tok = strtok_r(NULL, ",", &save)) {
    while (*tok == ' ' || *tok == '\t') tok++;
    char *e = tok + strlen(tok);
    while (e > tok && (e[-1] == ' ' || e[-1] == '\t' || e[-1] == '\r' || e[-1] == '\n')) *--e = 0;
    if (!*tok) continue;
    if (*out_n < 16) {
      snprintf(out[*out_n], 32, "%s", tok);
      (*out_n)++;
    }
  }
}

static void sys_base_set(const char *spec) {
  if (!spec || !*spec || strcmp(spec, "deny") == 0 || strcmp(spec, "none") == 0) {
    sys_base_mode = 0;
    sys_base_n = 0;
    return;
  }
  if (strcmp(spec, "*") == 0) {
    sys_base_mode = 1;
    sys_base_n = 0;
    return;
  }
  sys_base_mode = 2;
  sys_parse_list(spec, sys_base_routes, &sys_base_n);
  if (sys_base_n == 0) sys_base_mode = 0;
}

static void sys_policy_use_base(void) {
  sys_policy_mode = sys_base_mode;
  sys_policy_n = 0;
  if (sys_base_mode == 2) {
    for (int i = 0; i < sys_base_n; i++) {
      snprintf(sys_policy_routes[sys_policy_n++], 32, "%s", sys_base_routes[i]);
    }
  }
}

static void sys_policy_set_tok(const char *spec, const char *token) {
  if (sys_policy_locked) {
    fprintf(stderr, "[hn:os] system policy: guest set_policy ignored (host locked)\n");
    sys_policy_use_base();
    return;
  }
  if (sys_policy_token[0]) {
    if (!token || strcmp(token, sys_policy_token) != 0) {
      fprintf(stderr, "[hn:os] system policy: guest set_policy rejected (bad capability token)\n");
      sys_policy_use_base();
      return;
    }
  }
  int req_mode;
  char req_routes[16][32];
  int req_n = 0;
  if (!spec || !*spec || strcmp(spec, "deny") == 0 || strcmp(spec, "none") == 0) {
    req_mode = 0;
  } else if (strcmp(spec, "*") == 0) {
    req_mode = 1;
  } else {
    req_mode = 2;
    sys_parse_list(spec, req_routes, &req_n);
    if (req_n == 0) req_mode = 0;
  }
  sys_policy_n = 0;
  if (sys_base_mode == 0 || req_mode == 0) {
    sys_policy_mode = 0;
    return;
  }
  if (sys_base_mode == 1) {
    sys_policy_mode = req_mode;
    if (req_mode == 2) {
      for (int i = 0; i < req_n; i++) {
        snprintf(sys_policy_routes[sys_policy_n++], 32, "%s", req_routes[i]);
      }
    }
    return;
  }
  /* base = list: effective = requested ∩ base (or base when requested "*"). */
  if (req_mode == 1) {
    sys_policy_mode = 2;
    for (int i = 0; i < sys_base_n; i++) {
      snprintf(sys_policy_routes[sys_policy_n++], 32, "%s", sys_base_routes[i]);
    }
    return;
  }
  sys_policy_mode = 2;
  for (int i = 0; i < req_n; i++) {
    for (int j = 0; j < sys_base_n; j++) {
      if (sys_route_match(sys_base_routes[j], req_routes[i]) || sys_route_match(req_routes[i], sys_base_routes[j])) {
        snprintf(sys_policy_routes[sys_policy_n++], 32, "%s", req_routes[i]);
        break;
      }
    }
  }
  if (sys_policy_n == 0) sys_policy_mode = 0;
}

static bool sys_store_path(char *out, size_t cap) {
  const char *home = getenv("HOME");
  if (!home || !*home) return false;
  snprintf(out, cap, "%s/.html-native/store/default.json", home);
  return true;
}

static void sys_json_escape(const char *in, char *out, size_t cap) {
  size_t o = 0;
  for (const unsigned char *p = (const unsigned char *)in; *p && o + 7 < cap; p++) {
    if (*p == '"' || *p == '\\') {
      out[o++] = '\\';
      out[o++] = (char)*p;
    } else if (*p == '\n') {
      out[o++] = '\\'; out[o++] = 'n';
    } else if (*p == '\r') {
      out[o++] = '\\'; out[o++] = 'r';
    } else if (*p == '\t') {
      out[o++] = '\\'; out[o++] = 't';
    } else if (*p < 0x20) {
      o += (size_t)snprintf(out + o, cap - o, "\\u%04x", (unsigned)*p);
    } else {
      out[o++] = (char)*p;
    }
  }
  if (cap) out[o < cap ? o : cap - 1] = 0;
}

/* Decode one JSON string at *pp into out (unescape); advances *pp past quote. */
static bool sys_json_read_string(const char **pp, char *out, size_t cap) {
  const char *p = *pp;
  while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
  if (*p != '"') return false;
  p++;
  size_t o = 0;
  while (*p && *p != '"') {
    unsigned char c = (unsigned char)*p++;
    if (c == '\\' && *p) {
      c = (unsigned char)*p++;
      if (c == 'n') c = '\n';
      else if (c == 'r') c = '\r';
      else if (c == 't') c = '\t';
      else if (c == 'u') {
        unsigned v = 0;
        for (int k = 0; k < 4 && *p; k++, p++) {
          char h = *p;
          v = v * 16 + (unsigned)(h >= '0' && h <= '9' ? h - '0' : (h >= 'a' && h <= 'f' ? h - 'a' + 10 : (h >= 'A' && h <= 'F' ? h - 'A' + 10 : 0)));
        }
        c = (unsigned char)(v & 0xff);
      }
    }
    if (o + 1 < cap) out[o++] = (char)c;
  }
  if (*p != '"') return false;
  out[o] = 0;
  *pp = p + 1;
  return true;
}

static void sys_store_load(void) {
  char path[1024];
  if (!sys_store_path(path, sizeof(path))) return;
  FILE *f = fopen(path, "rb");
  if (!f) return;
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (n <= 0 || n > 1024 * 1024) { fclose(f); return; }
  char *buf = (char *)malloc((size_t)n + 1);
  if (!buf) { fclose(f); return; }
  size_t got = fread(buf, 1, (size_t)n, f);
  fclose(f);
  buf[got] = 0;
  const char *p = buf;
  while (*p) {
    while (*p && *p != '"') p++;
    if (!*p) break;
    char key[HN_STORE_KEY_MAX], val[HN_STORE_VAL_MAX];
    if (!sys_json_read_string(&p, key, sizeof(key))) break;
    while (*p && *p != ':') p++;
    if (!*p) break;
    p++;
    if (!sys_json_read_string(&p, val, sizeof(val))) break;
    if (sys_store_count < HN_STORE_MAX_ENTRIES && key[0]) {
      snprintf(sys_store[sys_store_count].key, sizeof(sys_store[sys_store_count].key), "%s", key);
      snprintf(sys_store[sys_store_count].value, sizeof(sys_store[sys_store_count].value), "%s", val);
      sys_store_count++;
    }
  }
  free(buf);
}

static void sys_store_save(void) {
  char path[1024];
  if (!sys_store_path(path, sizeof(path))) return;
  char dir[1024];
  snprintf(dir, sizeof(dir), "%s", path);
  char *slash = strrchr(dir, '/');
  if (slash) {
    *slash = 0;
    char cmd[1100];
    snprintf(cmd, sizeof(cmd), "%s/.html-native/store", getenv("HOME") ? getenv("HOME") : "");
    (void)mkdir(cmd, 0700);
  }
  FILE *f = fopen(path, "wb");
  if (!f) return;
  fputc('{', f);
  for (int i = 0; i < sys_store_count; i++) {
    char ek[HN_STORE_KEY_MAX * 2 + 8], ev[HN_STORE_VAL_MAX * 2 + 8];
    sys_json_escape(sys_store[i].key, ek, sizeof(ek));
    sys_json_escape(sys_store[i].value, ev, sizeof(ev));
    fprintf(f, "%s\"%s\":\"%s\"", i ? "," : "", ek, ev);
  }
  fputc('}', f);
  fclose(f);
}

static const char *sys_store_get(const char *key, char *out, size_t cap) {
  for (int i = 0; i < sys_store_count; i++) {
    if (strcmp(sys_store[i].key, key) == 0) {
      snprintf(out, cap, "%s", sys_store[i].value);
      return out;
    }
  }
  return NULL;
}

static void sys_store_set(const char *key, const char *value) {
  for (int i = 0; i < sys_store_count; i++) {
    if (strcmp(sys_store[i].key, key) == 0) {
      snprintf(sys_store[i].value, sizeof(sys_store[i].value), "%s", value);
      sys_store_save();
      return;
    }
  }
  if (sys_store_count >= HN_STORE_MAX_ENTRIES) {
    fprintf(stderr, "[hn:os] store: table full (%d entries); dropping key \"%s\"\n",
            HN_STORE_MAX_ENTRIES, key);
    return;
  }
  snprintf(sys_store[sys_store_count].key, sizeof(sys_store[sys_store_count].key),
           "%s", key);
  snprintf(sys_store[sys_store_count].value,
           sizeof(sys_store[sys_store_count].value), "%s", value);
  sys_store_count++;
  sys_store_save();
}

/* HTML-escape < > & (same subset as rt/hn_sys.c esc_html). */
static void sys_esc_html(const char *s, char *out, size_t cap) {
  if (!out || cap == 0) return;
  size_t i = 0;
  for (; *s && i + 6 < cap; s++) {
    switch (*s) {
    case '<': memcpy(out + i, "&lt;", 4); i += 4; break;
    case '>': memcpy(out + i, "&gt;", 4); i += 4; break;
    case '&': memcpy(out + i, "&amp;", 5); i += 5; break;
    default: out[i++] = *s;
    }
  }
  out[i] = 0;
}

static int hex_digit(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

/* Decode one application/x-www-form-urlencoded value up to '&' or end:
   %XX -> byte, '+' -> space; truncates to cap-1 bytes. */
static void url_decode(const char *src, size_t len, char *out, size_t cap) {
  const char *end = src + len;
  size_t i = 0;
  while (src < end && *src != '&' && i + 1 < cap) {
    if (*src == '+') {
      out[i++] = ' ';
      src++;
    } else if (*src == '%' && src + 2 < end) {
      int hi = hex_digit(src[1]), lo = hex_digit(src[2]);
      if (hi >= 0 && lo >= 0) {
        out[i++] = (char)((hi << 4) | lo);
        src += 3;
      } else {
        out[i++] = *src++;
      }
    } else {
      out[i++] = *src++;
    }
  }
  out[i] = 0;
}

/* Extract URL-decoded parameter `key` from a query string or form body
   (`q` may be NULL or start with '?'). Returns 1 when present. */
static int qparam(const char *q, const char *key, char *out, size_t cap) {
  if (!q || !key || !out || cap == 0) return 0;
  size_t kl = strlen(key);
  const char *p = q;
  while (*p) {
    while (*p == '&' || *p == '?') p++;
    if (!strncmp(p, key, kl) && p[kl] == '=') {
      const char *v = p + kl + 1;
      const char *e = v;
      while (*e && *e != '&') e++;
      url_decode(v, (size_t)(e - v), out, cap);
      return 1;
    }
    while (*p && *p != '&') p++;
  }
  return 0;
}

/* Match the complete route name, leaving the query for qparam. */
static int route_is(const char *route, const char *name) {
  size_t n = strlen(name);
  return !strncmp(route, name, n) && (!route[n] || route[n] == '?');
}

static void sys_hostname(char *out, size_t cap) {
  if (gethostname(out, cap) != 0) {
    snprintf(out, cap, "unknown");
    return;
  }
  out[cap - 1] = 0;
  if (!*out) snprintf(out, cap, "unknown");
}

static double sys_uptime_s(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
  return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

/* 1-minute load average scaled to a percentage (C99 prints the same shape). */
static double sys_cpu_load(void) {
  double load = 0;
  if (getloadavg(&load, 1) != 1) return -1;
  return load * 100.0;
}

/* macOS: sysctlbyname (same approximation as rt/hn_sys.c); other platforms 0. */
#ifdef __APPLE__
extern int sysctlbyname(const char *, void *, size_t *, const void *, size_t);
#endif

static long sys_mem_used_mb(void) {
#ifdef __APPLE__
  uint64_t total = 0, free_pgs = 0, inactive = 0;
  size_t sz = sizeof(total);
  if (sysctlbyname("hw.memsize", &total, &sz, NULL, 0) != 0 || total == 0)
    return 0;
  sz = sizeof(free_pgs);
  if (sysctlbyname("vm.page_free_count", &free_pgs, &sz, NULL, 0) != 0)
    free_pgs = 0;
  sz = sizeof(inactive);
  if (sysctlbyname("vm.page_inactive_count", &inactive, &sz, NULL, 0) != 0)
    inactive = 0;
  long pg = 4096;
  sz = sizeof(pg);
  if (sysctlbyname("vm.pagesize", &pg, &sz, NULL, 0) != 0 || pg <= 0)
    pg = 4096;
  uint64_t avail = (free_pgs + inactive) * (uint64_t)pg;
  return (long)((total > avail ? total - avail : 0) / 1048576);
#else
  return 0;
#endif
}

static long sys_mem_total_mb(void) {
#ifdef __APPLE__
  uint64_t v = 0;
  size_t sz = sizeof(v);
  if (sysctlbyname("hw.memsize", &v, &sz, NULL, 0) != 0) return 0;
  return (long)(v / 1048576);
#else
  return 0;
#endif
}

static long sys_disk_free_gb(void) {
  struct statvfs st;
  if (statvfs("/", &st) != 0) return -1;
  return (long)((double)st.f_bavail * (double)st.f_frsize / 1073741824.0);
}

/* -1 = unavailable. `pmset -g batt` is fast and needs no GUI session. */
static int sys_battery_pct(void) {
#ifdef __APPLE__
  FILE *f = popen("pmset -g batt 2>/dev/null", "r");
  if (!f) return -1;
  char line[512];
  int pct = -1;
  while (fgets(line, sizeof(line), f)) {
    char *pc = strchr(line, '%');
    if (!pc) continue;
    char *d = pc;
    while (d > line && d[-1] >= '0' && d[-1] <= '9') d--;
    if (d == pc) continue;
    int v = atoi(d);
    if (v >= 0 && v <= 100) {
      pct = v;
      break;
    }
  }
  if (pclose_pipe(f) != 0) return -1;
  return pct;
#else
  return -1;
#endif
}

/* Clipboard via pbcopy/pbpaste (macOS; harmless failure elsewhere). */
static int pclose_pipe(FILE *f);

static int pclose_pipe(FILE *f) {
  if (!f) return -1;
  errno = 0;
  int rc = pclose(f);
  /* When SIGCHLD is SIG_IGN (set to auto-reap launcher children), the kernel reaps
   * popen children automatically so pclose's waitpid returns ECHILD (-1). Treat
   * ECHILD as clean completion since the pipe output was already drained. */
  if (rc == -1 && errno == ECHILD) return 0;
  return rc;
}

static int sys_clip_set(const char *text) {
  FILE *f = popen("pbcopy", "w");
  if (!f) return 0;
  size_t n = strlen(text);
  int ok = (n == 0 || fwrite(text, 1, n, f) == n);
  if (pclose_pipe(f) != 0) ok = 0;
  return ok;
}

static void sys_clip_get(char *out, size_t cap) {
  if (!out || cap == 0) return;
  out[0] = 0;
  FILE *f = popen("pbpaste", "r");
  if (!f) return;
  size_t n = 0;
  int c;
  while ((c = fgetc(f)) != EOF) {
    if (n + 1 < cap) out[n++] = (char)c;
  }
  out[n] = 0;
  if (pclose_pipe(f) != 0) out[0] = 0;
}

/* Build the HTML fragment for one sys:// route (without the "sys://" prefix).
   `route` may include a query string; `form_body` is the optional
   application/x-www-form-urlencoded request body. Returns a heap string or
   NULL for an unknown route. Query params take precedence over body params;
   both are URL-decoded (see qparam). */
static char *sys_fragment(const char *route, const char *form_body) {
  const char *q = strchr(route, '?');
  char key[HN_STORE_KEY_MAX] = {0}, val[HN_STORE_VAL_MAX] = {0};
  char *out = malloc(HN_SYS_FRAG_CAP);
  if (!out) return NULL;
  out[0] = 0;
  if (route_is(route, "store/get")) {
    if (qparam(q, "key", key, sizeof(key)) ||
        qparam(form_body, "key", key, sizeof(key))) {
      char v[HN_STORE_VAL_MAX] = {0};
      char ev[HN_STORE_VAL_MAX * 6];
      const char *got = sys_store_get(key, v, sizeof(v));
      sys_esc_html(got ? got : "", ev, sizeof(ev));
      snprintf(out, HN_SYS_FRAG_CAP, "<span id=\"store-value\">%s</span>", ev);
    } else {
      snprintf(out, HN_SYS_FRAG_CAP, "<span>missing key</span>");
    }
  } else if (route_is(route, "store/set")) {
    int hk = qparam(q, "key", key, sizeof(key)) ||
             qparam(form_body, "key", key, sizeof(key));
    int hv = qparam(q, "value", val, sizeof(val)) ||
             qparam(form_body, "value", val, sizeof(val));
    if (hk && hv) {
      sys_store_set(key, val);
      char ev[HN_STORE_VAL_MAX * 6];
      sys_esc_html(val, ev, sizeof(ev));
      snprintf(out, HN_SYS_FRAG_CAP, "<span id=\"store-value\">%s</span>", ev);
    } else {
      snprintf(out, HN_SYS_FRAG_CAP, "<span>missing key/value</span>");
    }
  } else if (route_is(route, "store/count")) {
    snprintf(out, HN_SYS_FRAG_CAP, "<span>1</span>");
  } else if (route_is(route, "cpu")) {
    double load = sys_cpu_load();
    snprintf(out, HN_SYS_FRAG_CAP,
             "<div style=\"font-size:20;font-weight:700;color:#7fdbca\">%.0f%%</div>"
             "<div style=\"font-size:11;color:#6b7386\">CPU load average</div>",
             load < 0 ? 0.0 : load);
  } else if (route_is(route, "memory") || route_is(route, "mem")) {
    long used = sys_mem_used_mb(), total = sys_mem_total_mb();
    int pct = total > 0 ? (int)(used * 100 / total) : 0;
    snprintf(out, HN_SYS_FRAG_CAP,
             "<div style=\"font-size:20;font-weight:700;color:#7fdbca\">%ld MB</div>"
             "<div style=\"font-size:11;color:#6b7386\">%ld MB total (%d%%)</div>",
             used, total, pct);
  } else if (route_is(route, "disk")) {
    snprintf(out, HN_SYS_FRAG_CAP,
             "<div style=\"font-size:20;font-weight:700;color:#7fdbca\">%ld GB</div>"
             "<div style=\"font-size:11;color:#6b7386\">disk free</div>",
             sys_disk_free_gb());
  } else if (route_is(route, "uptime")) {
    snprintf(out, HN_SYS_FRAG_CAP,
             "<div style=\"font-size:20;font-weight:700;color:#7fdbca\">%.0f s</div>"
             "<div style=\"font-size:11;color:#6b7386\">uptime</div>",
             sys_uptime_s());
  } else if (route_is(route, "host")) {
    char hostname[256], escaped[1600];
    sys_hostname(hostname, sizeof(hostname));
    sys_esc_html(hostname, escaped, sizeof(escaped));
    snprintf(out, HN_SYS_FRAG_CAP,
             "<div style=\"font-size:16;font-weight:600;color:#e8eaf0\">%s</div>",
             escaped);
  } else if (route_is(route, "battery") || route_is(route, "power")) {
    int pct = sys_battery_pct();
    if (pct < 0) snprintf(out, HN_SYS_FRAG_CAP, "<span>battery unavailable</span>");
    else snprintf(out, HN_SYS_FRAG_CAP, "<div>%d%%</div><div>battery</div>", pct);
  } else if (route_is(route, "info")) {
    /* Same order as rt/hn_sys.c: host, cpu, memory, disk, battery, uptime. */
    static const char *routes[] = {"host", "cpu", "memory",
                                   "disk", "battery", "uptime"};
    size_t used = 0;
    for (size_t i = 0; i < sizeof(routes) / sizeof(routes[0]); i++) {
      char *item = sys_fragment(routes[i], NULL);
      if (!item) {
        free(out);
        return NULL;
      }
      size_t n = strlen(item);
      if (used + n < HN_SYS_FRAG_CAP) {
        memcpy(out + used, item, n + 1);
        used += n;
      }
      free(item);
    }
  } else if (route_is(route, "clipboard/get")) {
    char text[HN_SYS_CLIP_BYTES] = {0};
    char ev[HN_SYS_CLIP_BYTES * 6];
    sys_clip_get(text, sizeof(text));
    sys_esc_html(text, ev, sizeof(ev));
    snprintf(out, HN_SYS_FRAG_CAP, "<div id=\"clip\">%s</div>", ev);
  } else if (route_is(route, "clipboard/set")) {
    char v[HN_SYS_CLIP_BYTES] = {0};
    int ok = (qparam(q, "value", v, sizeof(v)) ||
              qparam(form_body, "value", v, sizeof(v))) &&
             sys_clip_set(v);
    snprintf(out, HN_SYS_FRAG_CAP,
             ok ? "<span>copied</span>" : "<span>clip unavailable</span>");
  } else if (route_is(route, "action")) {
    /* Declarative action emission: name, source (component id), ctx (URL-encoded JSON object).
     * Queued in host and returned by daemon poll_actions; never executes code in engine. */
    char nm[256] = {0}, src[128] = {0}, ctx_enc[4096] = {0};
    qparam(q, "name", nm, sizeof(nm));
    qparam(q, "source", src, sizeof(src));
    qparam(q, "ctx", ctx_enc, sizeof(ctx_enc));
    char nm_d[256], src_d[128], ctx_d[4096];
    snprintf(nm_d, sizeof(nm_d), "%s", nm);
    snprintf(src_d, sizeof(src_d), "%s", src);
    if (ctx_enc[0]) snprintf(ctx_d, sizeof(ctx_d), "%s", ctx_enc); else snprintf(ctx_d, sizeof(ctx_d), "{}");
    /* Validate ctx_d parses as JSON object or array, otherwise wrap as escaped string */
    char ctx_esc[4096 * 2]; ctx_esc[0] = 0;
    size_t ctx_esc_len = 0;
    json_escape_into(ctx_d, ctx_esc, sizeof(ctx_esc));
    char nm_esc[512], src_esc[256];
    json_escape_into(nm_d, nm_esc, sizeof(nm_esc));
    json_escape_into(src_d, src_esc, sizeof(src_esc));
    char entry[10000];
    /* ctx_d is JSON object if starts with { */
    int ctx_is_json = ctx_d[0] == '{';
    snprintf(entry, sizeof(entry),
             "{\"name\":\"%s\",\"source\":\"%s\",\"ctx\":%s}",
             nm_esc, src_esc, ctx_is_json ? ctx_d : "{}");
    if (!ctx_is_json) {
      /* fallback: keep raw escaped string in context._raw */
      snprintf(entry, sizeof(entry),
               "{\"name\":\"%s\",\"source\":\"%s\",\"ctx\":{\"_raw\":\"%s\"}}",
               nm_esc, src_esc, ctx_esc);
      (void)ctx_esc_len;
    }
    action_q_push(entry);
    fprintf(stderr, "[hn:os] action emit name=%s source=%s\n", nm_d, src_d);
    snprintf(out, HN_SYS_FRAG_CAP, "<span></span>");
  } else if (route_is(route, "open")) {
    char target[2048] = {0};
    int have = qparam(q, "url", target, sizeof(target)) ||
               qparam(form_body, "url", target, sizeof(target));
    /* Only allow safe external URL schemes; never pass flags (-a / -e) or arbitrary executable paths. */
    bool safe_scheme = strncmp(target, "https://", 8) == 0 || strncmp(target, "http://", 7) == 0 ||
                       strncmp(target, "mailto:", 7) == 0 || strncmp(target, "file://", 7) == 0;
    if (have && safe_scheme) {
      if (getenv("HN_GUI_DRYRUN")) {
        fprintf(stderr, "[hn:os] system.open: (dry-run) would launch %s\n", target);
        snprintf(out, HN_SYS_FRAG_CAP, "<span>opened</span>");
      } else {
#ifdef __APPLE__
      pid_t pid = fork();
      if (pid == 0) {
        execl("/usr/bin/open", "open", target, (char *)NULL);
        _exit(127);
      }
      fprintf(stderr, "[hn:os] system.open: launched %s (pid=%d)\n", target, (int)pid);
      snprintf(out, HN_SYS_FRAG_CAP, "<span>opened</span>");
#else
      fprintf(stderr, "[hn:os] system.open: unsupported platform for url %s\n", target);
      snprintf(out, HN_SYS_FRAG_CAP, "<span>open unsupported</span>");
#endif
      }
    } else {
      fprintf(stderr, "[hn:os] system.open: rejected unsafe or missing url (allow http/https/mailto/file)\n");
      snprintf(out, HN_SYS_FRAG_CAP, "<span>open denied</span>");
    }
  } else if (route_is(route, "notify")) {
    char text[1024] = {0};
    char title[256] = "html-native";
    qparam(q, "text", text, sizeof(text));
    qparam(q, "title", title, sizeof(title));
    qparam(form_body, "text", text, sizeof(text));
    qparam(form_body, "title", title, sizeof(title));
#ifdef __APPLE__
    if (text[0] && getenv("HN_GUI_DRYRUN")) {
      fprintf(stderr, "[hn:os] system.notify: (dry-run) would notify %s\n", text);
      snprintf(out, HN_SYS_FRAG_CAP, "<span>notified</span>");
    } else if (text[0]) {
      /* Escape backslashes and double quotes for AppleScript literal. */
      char te[2048], he[512];
      size_t tj = 0, hj = 0;
      for (const char *p = text; *p && tj + 2 < sizeof(te); p++) {
        if (*p == '\\' || *p == '"') te[tj++] = '\\';
        if (*p != '\n' && *p != '\r') te[tj++] = *p;
      }
      te[tj] = 0;
      for (const char *p = title; *p && hj + 2 < sizeof(he); p++) {
        if (*p == '\\' || *p == '"') he[hj++] = '\\';
        if (*p != '\n' && *p != '\r') he[hj++] = *p;
      }
      he[hj] = 0;
      char script[2700];
      snprintf(script, sizeof(script), "display notification \"%s\" with title \"%s\"", te, he);
      pid_t pid = fork();
      if (pid == 0) {
        execl("/usr/bin/osascript", "osascript", "-e", script, (char *)NULL);
        _exit(127);
      }
      fprintf(stderr, "[hn:os] system.notify: sent notification title=%s\n", title);
      snprintf(out, HN_SYS_FRAG_CAP, "<span>notified</span>");
    } else {
      snprintf(out, HN_SYS_FRAG_CAP, "<span>missing text</span>");
    }
#else
    fprintf(stderr, "[hn:os] system.notify: %s (unsupported platform)\n", text);
    snprintf(out, HN_SYS_FRAG_CAP, "<span>notify unsupported</span>");
#endif
  } else {
    free(out);
    return NULL;
  }
  return out;
}

static void sys_policy_set(const char *spec) { sys_policy_set_tok(spec, NULL); }

static wasm_trap_t *cb_system_set_policy(void *env, wasmtime_caller_t *caller,
                                         const wasmtime_val_t *args, size_t nargs,
                                         wasmtime_val_t *results, size_t nresults) {
  (void)env;
  (void)nargs;
  (void)nresults;
  int32_t ptr = args[0].of.i32, len = args[1].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASM_I32;
  results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/system.set_policy: guest memory export not found");
  if (len < 0 || len > 1024 || ptr < 0 || (len > 0 && !range_ok(mem_size, ptr, len))) {
    fprintf(stderr, "[hn:os] system.set_policy: bad ptr=%d len=%d\n", ptr, len);
    return NULL;
  }
  char spec[1025];
  if (len > 0) memcpy(spec, base + (size_t)ptr, (size_t)len);
  spec[len] = 0;
  sys_policy_set(spec);
  if (sys_policy_mode == 1) {
    fprintf(stderr, "[hn:os] system policy: allow all\n");
  } else if (sys_policy_mode == 0) {
    fprintf(stderr, "[hn:os] system policy: deny all\n");
  } else {
    char eff[512] = {0};
    size_t used = 0;
    for (int i = 0; i < sys_policy_n && used + 34 < sizeof(eff); i++) {
      used += (size_t)snprintf(eff + used, sizeof(eff) - used, "%s%s", i ? "," : "", sys_policy_routes[i]);
    }
    fprintf(stderr, "[hn:os] system policy: %s\n", eff);
  }
  results[0].of.i32 = 0;
  return NULL;
}

static wasm_trap_t *cb_system_set_policy_token(void *env, wasmtime_caller_t *caller,
                                               const wasmtime_val_t *args, size_t nargs,
                                               wasmtime_val_t *results, size_t nresults) {
  (void)nargs; (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t spec_ptr = args[0].of.i32, spec_len = args[1].of.i32;
  int32_t tok_ptr = args[2].of.i32, tok_len = args[3].of.i32;
  uint8_t *base = NULL; size_t mem_size = 0;
  results[0].kind = WASMTIME_I32; results[0].of.i32 = HN_ERR_BAD_BUF;
  if (!caller_memory(caller, &base, &mem_size)) return NULL;
  if (spec_len < 0 || spec_len > 1024 || tok_len < 0 || tok_len > 127 ||
      !range_ok(mem_size, spec_ptr, spec_len) || !range_ok(mem_size, tok_ptr, tok_len)) return NULL;
  char spec[1025], tok[128];
  memcpy(spec, base + (size_t)spec_ptr, (size_t)spec_len); spec[spec_len] = 0;
  memcpy(tok, base + (size_t)tok_ptr, (size_t)tok_len); tok[tok_len] = 0;
  sys_policy_set_tok(spec, tok);
  (void)st;
  results[0].of.i32 = 0;
  return NULL;
}

static wasm_trap_t *cb_system_request(void *env, wasmtime_caller_t *caller,
                                      const wasmtime_val_t *args, size_t nargs,
                                      wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t url_ptr = args[0].of.i32, url_len = args[1].of.i32;
  int32_t body_ptr = args[2].of.i32, body_len = args[3].of.i32;
  int32_t out_ptr = args[4].of.i32, out_cap = args[5].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_ERR_DENIED;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/system.request: guest memory export not found");
  if (url_len <= 0 || url_len > HN_SYS_MAX_URL || url_ptr < 0 ||
      !range_ok(mem_size, url_ptr, url_len)) {
    fprintf(stderr, "[hn:os] system.request: bad url ptr=%d len=%d (mem=%zu)\n",
            url_ptr, url_len, mem_size);
    return NULL;
  }
  if (body_len < 0 || body_len > (int32_t)HN_SYS_MAX_BODY || body_ptr < 0 ||
      (body_len > 0 && !range_ok(mem_size, body_ptr, body_len))) {
    fprintf(stderr, "[hn:os] system.request: bad body ptr=%d len=%d\n", body_ptr,
            body_len);
    return NULL;
  }
  if (out_cap < 0 || out_ptr < 0 ||
      (out_cap > 0 && !range_ok(mem_size, out_ptr, out_cap))) {
    fprintf(stderr, "[hn:os] system.request: bad out ptr=%d cap=%d (mem=%zu)\n",
            out_ptr, out_cap, mem_size);
    results[0].of.i32 = HN_ERR_BAD_BUF;
    return NULL;
  }
  char url[HN_SYS_MAX_URL + 1];
  memcpy(url, base + (size_t)url_ptr, (size_t)url_len);
  url[url_len] = 0;
  if (memchr(url, '\0', (size_t)url_len) != NULL) {
    fprintf(stderr, "[hn:os] system.request: url contains NUL\n");
    return NULL;
  }
  char body[HN_SYS_MAX_BODY + 1];
  body[0] = 0;
  if (body_len > 0) {
    memcpy(body, base + (size_t)body_ptr, (size_t)body_len);
    body[body_len] = 0;
    if (memchr(body, '\0', (size_t)body_len) != NULL) {
      fprintf(stderr, "[hn:os] system.request: body contains NUL\n");
      return NULL;
    }
  }
  if (strncmp(url, "sys://", 6) != 0) {
    fprintf(stderr,
            "[hn:os] system.request: unsupported url \"%s\" (only sys://)\n",
            url);
    results[0].of.i32 = HN_ERR_NOT_FOUND;
    return NULL;
  }
  st->sys_requests++;
  const char *mdeny = manifest_policy_deny_reason(url + 6);
  if (mdeny) {
    st->sys_denied++;
    fprintf(stderr, "[hn:os] system.request: denied by host policy (%s): sys://%s\n", mdeny, url + 6);
    results[0].of.i32 = HN_ERR_DENIED;
    return NULL;
  }
  if (!sys_policy_allows(url + 6)) {
    st->sys_denied++;
    fprintf(stderr, "[hn:os] system.request: denied by host policy: %s\n", url);
    results[0].of.i32 = HN_ERR_DENIED;
    return NULL;
  }
  char *frag = sys_fragment(url + 6, body);
  if (!frag) {
    fprintf(stderr, "[hn:os] system.request: unknown sys:// route: %s\n", url);
    results[0].of.i32 = HN_ERR_NOT_FOUND;
    return NULL;
  }
  size_t len = strlen(frag);
  size_t copy_len = len < (size_t)out_cap ? len : (size_t)out_cap;
  if (copy_len > 0) memcpy(base + (size_t)out_ptr, frag, copy_len);
  if (st->verbose) {
    fprintf(stderr, "[hn:os] system.request(%s) -> %zu bytes (copied %zu)\n", url,
            len, copy_len);
  }
  free(frag);
  results[0].of.i32 = (int32_t)len;
  return NULL;
}

/* ------------------------------------------------------------------------- */
/* M3: hn:os/net (raw TCP, blocking M3 client)                               */

/* Allowlist from --allow-host or $HN_ALLOW_HOST: comma-separated exact
   hostnames (case-insensitive), "*" allows all, empty/missing denies all. */
static const char *net_allowlist(const hn_host_t *st) {
  return st->allow_host ? st->allow_host : getenv("HN_ALLOW_HOST");
}

static int net_host_allowed(const char *list, const char *host) {
  if (!list || !*list || !host || !*host) return 0;
  size_t hl = strlen(host);
  const char *p = list;
  while (*p) {
    while (*p == ',' || *p == ' ' || *p == '\t') p++;
    const char *start = p;
    while (*p && *p != ',') p++;
    const char *end = p;
    while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
    size_t n = (size_t)(end - start);
    if (n == 1 && start[0] == '*') return 1;
    if (n == hl && strncasecmp(start, host, n) == 0) return 1;
  }
  return 0;
}

static int64_t net_now_ms(void) { return now_ns() / 1000000LL; }

static int net_connect_common(hn_host_t *st, const char *host, int port, const char *op) {
  const char *allow = net_allowlist(st);
  if (!net_host_allowed(allow, host)) {
    st->net_denied++;
    fprintf(stderr,
            "[hn:os] %s host=\"%s\" port=%d -> -3 (denied by allowlist "
            "\"%s\")\n",
            op, host, port, allow && *allow ? allow : "(empty)");
    return HN_NET_ERR_DENIED;
  }
  int slot = -1;
  for (int i = 1; i <= HN_NET_MAX_FDS; i++) {
    if (st->net_fds[i] < 0) {
      slot = i;
      break;
    }
  }
  if (slot < 0) {
    fprintf(stderr, "[hn:os] %s host=\"%s\" port=%d -> -1 (fd table full, max %d)\n",
            op, host, port, HN_NET_MAX_FDS);
    return HN_NET_ERR_FAIL;
  }
  char portstr[16];
  snprintf(portstr, sizeof(portstr), "%d", port);
  struct addrinfo hints;
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  struct addrinfo *res = NULL;
  int gai = getaddrinfo(host, portstr, &hints, &res);
  if (gai != 0 || !res) {
    fprintf(stderr, "[hn:os] %s host=\"%s\" port=%d -> -1 (getaddrinfo: %s)\n",
            op, host, port, gai_strerror(gai));
    if (res) freeaddrinfo(res);
    return HN_NET_ERR_FAIL;
  }
  int64_t deadline = net_now_ms() + HN_NET_CONNECT_TIMEOUT_MS;
  int sock = -1, last_errno = 0;
  for (struct addrinfo *ai = res; ai && sock < 0; ai = ai->ai_next) {
    int s = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
    if (s < 0) {
      last_errno = errno;
      continue;
    }
    int flags = fcntl(s, F_GETFL, 0);
    if (flags < 0 || fcntl(s, F_SETFL, flags | O_NONBLOCK) < 0) {
      last_errno = errno;
      close(s);
      continue;
    }
    int rc = connect(s, ai->ai_addr, ai->ai_addrlen);
    if (rc != 0 && errno == EINPROGRESS) {
      for (;;) {
        int64_t remain = deadline - net_now_ms();
        if (remain <= 0) {
          last_errno = ETIMEDOUT;
          break;
        }
        struct pollfd pfd;
        pfd.fd = s;
        pfd.events = POLLOUT;
        pfd.revents = 0;
        int pr = poll(&pfd, 1, (int)remain);
        if (pr < 0) {
          if (errno == EINTR) continue;
          last_errno = errno;
          break;
        }
        if (pr == 0) {
          last_errno = ETIMEDOUT;
          break;
        }
        int soerr = 0;
        socklen_t slen = sizeof(soerr);
        if (getsockopt(s, SOL_SOCKET, SO_ERROR, &soerr, &slen) != 0) {
          last_errno = errno;
          break;
        }
        if (soerr != 0) {
          last_errno = soerr;
          break;
        }
        rc = 0;
        break;
      }
    } else if (rc != 0) {
      last_errno = errno;
    }
    if (rc == 0) {
      struct timeval tv;
      tv.tv_sec = HN_NET_IO_TIMEOUT_S;
      tv.tv_usec = 0;
      if (fcntl(s, F_SETFL, flags) != 0 ||
          setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)) != 0 ||
          setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv)) != 0) {
        last_errno = errno;
        close(s);
        rc = -1;
        continue;
      }
      sock = s;
      break;
    }
    close(s);
  }
  freeaddrinfo(res);
  if (sock < 0) {
    fprintf(stderr, "[hn:os] %s host=\"%s\" port=%d -> -1 (%s)\n", op, host,
            port, last_errno ? strerror(last_errno) : "connect failed");
    return HN_NET_ERR_FAIL;
  }
  st->net_fds[slot] = sock;
  return slot;
}

static wasm_trap_t *cb_net_connect(void *env, wasmtime_caller_t *caller,
                                   const wasmtime_val_t *args, size_t nargs,
                                   wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t host_ptr = args[0].of.i32, host_len = args[1].of.i32;
  int32_t port = args[2].of.i32;
  st->net_requests++;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_NET_ERR_ARG;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/net.connect: guest memory export not found");
  if (host_len <= 0 || host_len > 255 || host_ptr < 0 ||
      !range_ok(mem_size, host_ptr, host_len)) {
    fprintf(stderr, "[hn:os] net.connect: bad host ptr=%d len=%d\n", host_ptr,
            host_len);
    return NULL;
  }
  char host[256];
  memcpy(host, base + (size_t)host_ptr, (size_t)host_len);
  host[host_len] = 0;
  if (memchr(host, '\0', (size_t)host_len) != NULL) {
    fprintf(stderr, "[hn:os] net.connect: host contains NUL\n");
    return NULL;
  }
  if (port <= 0 || port > 65535) {
    fprintf(stderr, "[hn:os] net.connect: bad port %d\n", port);
    return NULL;
  }
  int slot = net_connect_common(st, host, port, "net.connect");
  if (slot > 0) {
    fprintf(stderr, "[hn:os] net.connect host=\"%s\" port=%d -> fd=%d\n", host,
            port, slot);
  }
  results[0].of.i32 = slot;
  return NULL;
}

static wasm_trap_t *cb_net_tls_connect(void *env, wasmtime_caller_t *caller,
                                       const wasmtime_val_t *args, size_t nargs,
                                       wasmtime_val_t *results, size_t nresults) {
  (void)nargs; (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t host_ptr = args[0].of.i32, host_len = args[1].of.i32;
  int32_t port = args[2].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = HN_NET_ERR_ARG;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/net.tls_connect: guest memory export not found");
  if (host_len <= 0 || host_len > 255 || host_ptr < 0 || !range_ok(mem_size, host_ptr, host_len) ||
      port <= 0 || port > 65535) {
    return NULL;
  }
  char host[256];
  memcpy(host, base + (size_t)host_ptr, (size_t)host_len);
  host[host_len] = 0;
  if (memchr(host, '\0', (size_t)host_len) != NULL) return NULL;
#ifndef HN_HAVE_TLS
  fprintf(stderr, "[hn:os] tls.connect host=\"%s\": TLS not built (no OpenSSL)\n", host);
  results[0].of.i32 = HN_NET_ERR_FAIL;
  return NULL;
#else
  int slot = net_connect_common(st, host, port, "tls.connect");
  if (slot <= 0) { results[0].of.i32 = slot; return NULL; }
  if (!st->tls_ctx) {
    st->tls_ctx = SSL_CTX_new(TLS_client_method());
    if (st->tls_ctx) {
      if (st->tls_ca_path) {
        if (SSL_CTX_load_verify_locations(st->tls_ctx, st->tls_ca_path, NULL) != 1)
          fprintf(stderr, "[hn:os] tls: load CA %s failed\n", st->tls_ca_path);
      } else {
        SSL_CTX_set_default_verify_paths(st->tls_ctx);
      }
    }
  }
  if (!st->tls_ctx) {
    fprintf(stderr, "[hn:os] tls.connect: SSL_CTX_new failed\n");
    close(st->net_fds[slot]); st->net_fds[slot] = -1;
    results[0].of.i32 = HN_NET_ERR_FAIL; return NULL;
  }
  SSL *ssl = SSL_new(st->tls_ctx);
  if (!ssl) { close(st->net_fds[slot]); st->net_fds[slot] = -1; results[0].of.i32 = HN_NET_ERR_FAIL; return NULL; }
  SSL_set_fd(ssl, st->net_fds[slot]);
  SSL_set_tlsext_host_name(ssl, host);
  if (!st->tls_insecure) {
    SSL_set_verify(ssl, SSL_VERIFY_PEER, NULL);
    SSL_set1_host(ssl, host);
  } else {
    SSL_set_verify(ssl, SSL_VERIFY_NONE, NULL);
  }
  if (SSL_connect(ssl) != 1) {
    unsigned long e = ERR_get_error();
    char ebuf[256] = "handshake failed";
    if (e) ERR_error_string_n(e, ebuf, sizeof(ebuf));
    fprintf(stderr, "[hn:os] tls.connect host=\"%s\" port=%d -> -1 (%s)\n", host, port, ebuf);
    SSL_free(ssl);
    close(st->net_fds[slot]); st->net_fds[slot] = -1;
    results[0].of.i32 = HN_NET_ERR_FAIL;
    return NULL;
  }
  st->net_ssl[slot] = ssl;
  fprintf(stderr, "[hn:os] tls.connect host=\"%s\" port=%d -> fd=%d (%s)\n", host, port, slot, SSL_get_version(ssl));
  results[0].of.i32 = slot;
  return NULL;
#endif
}

static wasm_trap_t *cb_net_gunzip(void *env, wasmtime_caller_t *caller,
                                  const wasmtime_val_t *args, size_t nargs,
                                  wasmtime_val_t *results, size_t nresults) {
  (void)env; (void)nargs; (void)nresults;
  int32_t in_ptr = args[0].of.i32, in_len = args[1].of.i32;
  int32_t out_ptr = args[2].of.i32, out_cap = args[3].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = -1;
  if (!caller_memory(caller, &base, &mem_size)) return NULL;
  if (in_len < 0 || out_cap < 0 || !range_ok(mem_size, in_ptr, in_len) || !range_ok(mem_size, out_ptr, out_cap)) return NULL;
  z_stream zs;
  memset(&zs, 0, sizeof(zs));
  if (inflateInit2(&zs, 16 + MAX_WBITS) != Z_OK) return NULL;
  zs.next_in = base + (size_t)in_ptr;
  zs.avail_in = (uInt)in_len;
  zs.next_out = base + (size_t)out_ptr;
  zs.avail_out = (uInt)out_cap;
  int rc = inflate(&zs, Z_FINISH);
  if (rc == Z_STREAM_END) {
    results[0].of.i32 = (int32_t)zs.total_out;
  } else {
    results[0].of.i32 = -2;
  }
  inflateEnd(&zs);
  return NULL;
}

static wasm_trap_t *cb_net_read(void *env, wasmtime_caller_t *caller,
                                const wasmtime_val_t *args, size_t nargs,
                                wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t fd = args[0].of.i32;
  int32_t out_ptr = args[1].of.i32, out_cap = args[2].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = -1;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/net.read: guest memory export not found");
  if (fd < 1 || fd > HN_NET_MAX_FDS || st->net_fds[fd] < 0) {
    fprintf(stderr, "[hn:os] net.read: invalid fd %d\n", fd);
    return NULL;
  }
  if (out_cap < 0 || out_ptr < 0 ||
      (out_cap > 0 && !range_ok(mem_size, out_ptr, out_cap))) {
    fprintf(stderr, "[hn:os] net.read: bad buffer ptr=%d cap=%d\n", out_ptr,
            out_cap);
    return NULL;
  }
  if (out_cap == 0) {
    results[0].of.i32 = 0;
    return NULL;
  }
  ssize_t n;
#ifdef HN_HAVE_TLS
  if (st->net_ssl[fd]) {
    int r = SSL_read(st->net_ssl[fd], base + (size_t)out_ptr, (int)out_cap);
    if (r > 0) {
      n = r;
    } else {
      int e = SSL_get_error(st->net_ssl[fd], r);
      n = (e == SSL_ERROR_ZERO_RETURN) ? 0 : -1;
    }
  } else
#endif
  {
    do {
      n = read(st->net_fds[fd], base + (size_t)out_ptr, (size_t)out_cap);
    } while (n < 0 && errno == EINTR);
  }
  if (n < 0) {
    fprintf(stderr, "[hn:os] net.read fd=%d -> -1 (%s)\n", fd,
            (errno == EAGAIN || errno == EWOULDBLOCK) ? "timeout"
                                                      : strerror(errno));
    return NULL;
  }
  if (st->verbose) {
    fprintf(stderr, "[hn:os] net.read fd=%d -> %zd bytes%s\n", fd, n,
            n == 0 ? " (eof)" : "");
  }
  results[0].of.i32 = (int32_t)n;
  return NULL;
}

static wasm_trap_t *cb_net_read_nb(void *env, wasmtime_caller_t *caller,
                                   const wasmtime_val_t *args, size_t nargs,
                                   wasmtime_val_t *results, size_t nresults) {
  (void)nargs; (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t fd = args[0].of.i32;
  int32_t out_ptr = args[1].of.i32, out_cap = args[2].of.i32;
  uint8_t *base = NULL; size_t mem_size = 0;
  results[0].kind = WASMTIME_I32; results[0].of.i32 = -1;
  if (!caller_memory(caller, &base, &mem_size)) return NULL;
  if (fd < 1 || fd > HN_NET_MAX_FDS || st->net_fds[fd] < 0) return NULL;
  if (out_cap < 0 || out_ptr < 0 || (out_cap > 0 && !range_ok(mem_size, out_ptr, out_cap))) return NULL;
  if (out_cap == 0) { results[0].of.i32 = 0; return NULL; }
  struct pollfd pfd;
  pfd.fd = st->net_fds[fd];
  pfd.events = POLLIN;
  pfd.revents = 0;
  int pr = poll(&pfd, 1, 0);
  if (pr <= 0) { results[0].of.i32 = 0; return NULL; } // 0 = no data yet
#ifdef HN_HAVE_TLS
  if (st->net_ssl[fd]) {
    int r = SSL_read(st->net_ssl[fd], base + (size_t)out_ptr, (int)out_cap);
    if (r > 0) results[0].of.i32 = r;
    else if (SSL_get_error(st->net_ssl[fd], r) == SSL_ERROR_ZERO_RETURN) results[0].of.i32 = -5;
    else results[0].of.i32 = -1;
    return NULL;
  }
#endif
  ssize_t n = read(st->net_fds[fd], base + (size_t)out_ptr, (size_t)out_cap);
  if (n > 0) results[0].of.i32 = (int32_t)n;
  else if (n == 0) results[0].of.i32 = -5;
  else if (errno == EAGAIN || errno == EWOULDBLOCK) results[0].of.i32 = 0;
  else results[0].of.i32 = -1;
  return NULL;
}

static wasm_trap_t *cb_net_write(void *env, wasmtime_caller_t *caller,
                                 const wasmtime_val_t *args, size_t nargs,
                                 wasmtime_val_t *results, size_t nresults) {
  (void)nargs;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t fd = args[0].of.i32;
  int32_t ptr = args[1].of.i32, len = args[2].of.i32;
  uint8_t *base = NULL;
  size_t mem_size = 0;
  results[0].kind = WASMTIME_I32;
  results[0].of.i32 = -1;
  if (!caller_memory(caller, &base, &mem_size))
    return trap_from_msg("hn:os/net.write: guest memory export not found");
  if (fd < 1 || fd > HN_NET_MAX_FDS || st->net_fds[fd] < 0) {
    fprintf(stderr, "[hn:os] net.write: invalid fd %d\n", fd);
    return NULL;
  }
  if (len < 0 || ptr < 0 || (len > 0 && !range_ok(mem_size, ptr, len))) {
    fprintf(stderr, "[hn:os] net.write: bad buffer ptr=%d len=%d\n", ptr, len);
    return NULL;
  }
  if (len == 0) {
    results[0].of.i32 = 0;
    return NULL;
  }
  ssize_t n;
#ifdef HN_HAVE_TLS
  if (st->net_ssl[fd]) {
    int r = SSL_write(st->net_ssl[fd], base + (size_t)ptr, (int)len);
    n = (r > 0) ? r : -1;
  } else
#endif
  {
    do {
      n = write(st->net_fds[fd], base + (size_t)ptr, (size_t)len);
    } while (n < 0 && errno == EINTR);
  }
  if (n < 0) {
    fprintf(stderr, "[hn:os] net.write fd=%d -> -1 (%s)\n", fd,
            (errno == EAGAIN || errno == EWOULDBLOCK) ? "timeout"
                                                      : strerror(errno));
    return NULL;
  }
  if (st->verbose) {
    fprintf(stderr, "[hn:os] net.write fd=%d -> %zd of %d bytes\n", fd, n, len);
  }
  results[0].of.i32 = (int32_t)n;
  return NULL;
}

static wasm_trap_t *cb_net_close(void *env, wasmtime_caller_t *caller,
                                 const wasmtime_val_t *args, size_t nargs,
                                 wasmtime_val_t *results, size_t nresults) {
  (void)caller;
  (void)nargs;
  (void)results;
  (void)nresults;
  hn_host_t *st = (hn_host_t *)env;
  int32_t fd = args[0].of.i32;
  if (fd >= 1 && fd <= HN_NET_MAX_FDS) {
#ifdef HN_HAVE_TLS
    if (st->net_ssl[fd]) {
      SSL_shutdown(st->net_ssl[fd]);
      SSL_free(st->net_ssl[fd]);
      st->net_ssl[fd] = NULL;
    }
#endif
    if (st->net_fds[fd] >= 0) {
      int s = st->net_fds[fd];
      st->net_fds[fd] = -1;
      close(s);
      fprintf(stderr, "[hn:os] net.close fd=%d\n", fd);
    }
    /* already closed / never opened: idempotent no-op */
    return NULL;
  }
  fprintf(stderr, "[hn:os] net.close: invalid fd %d (ignored)\n", fd);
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
          "  --extra-css <file>  append CSS after sidecar <page>.css\n"
          "  --tls-ca <file>     verify TLS server cert against this CA bundle (PEM)\n"
          "  --tls-insecure      skip TLS certificate/hostname verification (tests only)\n"
          "  --daemon            stdin JSON-lines subset (ping/event/shot/text/dom/dump/stats/eval/close; headless, --page)\n"
          "  --sys-policy <list> host base sys:// policy (\"*\" all, \"deny\" none, comma routes);\n"
          "                      guest set_policy can only narrow; default $HN_SYS_POLICY or allow all\n"
          "  --sys-policy-locked ignore guest set_policy entirely (host capability policy only)\n"
          "  --sys-policy-token T guest set_policy must present matching capability token\n"
          "  --events <file>     synthetic event script (move/down/up/scroll/key/\n"
          "                      wait/close; # comments); headless or with --window\n"
          "  --allow-host <list> comma-separated hostnames allowed for\n"
          "                      hn:os/net.connect (\"*\" = all; empty = deny all;\n"
          "                      default: $HN_ALLOW_HOST or deny all)\n"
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
  /* Store memory limiter is zero-overhead at runtime -> default ON (512 MiB).
   * Epoch interruption adds per-block checks (~2x raster cost) -> opt-in via --exec-budget-ms / HN_EXEC_BUDGET_MS. */
  st->max_memory_bytes = 512ULL * 1024ULL * 1024ULL;
  st->exec_budget_ms = 0;
  if (getenv("HN_MAX_MEMORY_MB")) { int mb = atoi(getenv("HN_MAX_MEMORY_MB")); if (mb >= 0) st->max_memory_bytes = (uint64_t)mb * 1024ULL * 1024ULL; }
  if (getenv("HN_EXEC_BUDGET_MS")) { int ms = atoi(getenv("HN_EXEC_BUDGET_MS")); if (ms >= 0) st->exec_budget_ms = ms; }
  st->width = HN_DEFAULT_WIDTH;
  st->height = HN_DEFAULT_HEIGHT;
  st->frames = HN_DEFAULT_FRAMES;
  st->timeout_ms = HN_DEFAULT_TIMEOUT_MS;
  for (int i = 1; i <= HN_NET_MAX_FDS; i++) st->net_fds[i] = -1;
  st->headless = true;
  st->window_mode = false;
  st->interactive = false;
  st->daemon = false;
  st->daemon_eof = false;
  st->daemon_len = 0;
  st->frames_limited = false;
  bool frames_given = false;
  for (int i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (strcmp(a, "--help") == 0 || strcmp(a, "-h") == 0) {
      return 1;
    } else if (strcmp(a, "--page") == 0 && i + 1 < argc) {
      st->page_path = argv[++i];
    } else if (strcmp(a, "--extra-css") == 0 && i + 1 < argc) {
      st->extra_css_path = argv[++i];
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
    } else if (strcmp(a, "--sys-policy") == 0 && i + 1 < argc) {
      sys_base_set(argv[++i]);
    } else if (strcmp(a, "--sys-policy-token") == 0 && i + 1 < argc) {
      snprintf(sys_policy_token, sizeof(sys_policy_token), "%s", argv[++i]);
    } else if (strcmp(a, "--sys-policy-locked") == 0) {
      sys_policy_locked = true;
    } else if (strcmp(a, "--tls-ca") == 0 && i + 1 < argc) {
      st->tls_ca_path = argv[++i];
    } else if (strcmp(a, "--tls-insecure") == 0) {
      st->tls_insecure = true;
    } else if (strcmp(a, "--daemon") == 0 || strcmp(a, "--ipc") == 0) {
      st->daemon = true;
    } else if (strcmp(a, "--events") == 0 && i + 1 < argc) {
      st->events_path = argv[++i];
    } else if (strcmp(a, "--allow-host") == 0 && i + 1 < argc) {
      st->allow_host = argv[++i];
    } else if (strcmp(a, "--window") == 0) {
      st->window_mode = true;
    } else if (strcmp(a, "--max-memory-mb") == 0 && i + 1 < argc) {
      int32_t mb = 0; if (!parse_i32(argv[++i], &mb) || mb < 0) return 2;
      st->max_memory_bytes = (uint64_t)mb * 1024ULL * 1024ULL;
    } else if (strcmp(a, "--exec-budget-ms") == 0 && i + 1 < argc) {
      int32_t ms = 0; if (!parse_i32(argv[++i], &ms) || ms < 0) return 2;
      st->exec_budget_ms = ms;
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
  st->interactive = st->window_mode || st->events_path != NULL || st->daemon;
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
  /* Self-contained release layout:
   *   <pkg>/bin/hn-host + <pkg>/share/hn/engine.wasm
   *   <pkg>/libexec/hn-engine/engine.wasm */
  char release_p[PATH_MAX];
  snprintf(release_p, sizeof(release_p), "%s/../share/hn/engine.wasm", dir);
  if (access(release_p, R_OK) == 0) { snprintf(out, out_sz, "%s", release_p); return true; }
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
#ifdef SIGCHLD
  signal(SIGCHLD, SIG_IGN);
#endif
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
  sys_store_load();
  /* M3: writing to a closed socket / pbcopy pipe must return EPIPE, not kill
     the host process with SIGPIPE. */
  signal(SIGPIPE, SIG_IGN);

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
  manifest_policy_load((const char *)st->page);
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
  {
    const char *allow = net_allowlist(st);
    fprintf(stderr, "[hn:os] net allowlist: %s\n",
            allow && *allow ? allow : "(deny all)");
  }

  /* 3. read + compile wasm */
  int64_t t0 = now_ns();
  if (!read_entire_file(wasm_file, &wasm_bytes, &wasm_len, err, sizeof(err))) {
    fprintf(stderr, "[host] wasm: %s\n", err);
    free(wasm_file);
    return 1;
  }
  st->wasm_read_ms = ns_to_ms(now_ns() - t0);

  wasm_config_t *cfg = wasm_config_new();
  if (cfg && st->exec_budget_ms > 0) wasmtime_config_epoch_interruption_set(cfg, true);
  engine = wasm_engine_new_with_config(cfg);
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
  st->wasm_ctx = ctx;
  st->engine_ref = engine;
  if (st->max_memory_bytes > 0) {
    wasmtime_store_limiter(store, (int64_t)st->max_memory_bytes, -1, -1, -1, -1);
  }
  if (st->exec_budget_ms > 0) refresh_epoch_deadline(st);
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
      {"hn:os/window", "caret_rect", {WASM_I32, WASM_I32, WASM_I32, WASM_I32, 0}, 4, WASM_I32, true,
       cb_window_caret_rect},
      {"hn:os/util", "regex_match", {WASM_I32, WASM_I32, WASM_I32, WASM_I32, 0}, 4, WASM_I32, true,
       cb_util_regex_match},
      {"hn:os/window", "close", {0, 0, 0, 0}, 0, WASM_I32, false,
       cb_window_close},
      {"hn:os/event", "next", {WASM_I32, WASM_I32, WASM_I32, 0}, 3, WASM_I32,
       true, cb_event_next},
      {"hn:os/app", "sidecar_css", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32,
       true, cb_app_sidecar_css},
      {"hn:os/app", "publish_text", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32,
       true, cb_app_publish_text},
      {"hn:os/app", "publish_dom", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32, true,
       cb_app_publish_dom},
      {"hn:os/app", "publish_title", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32, true,
       cb_app_publish_title},
      {"hn:os/app", "reload_ack", {WASM_I32, 0, 0, 0}, 1, WASM_I32, true,
       cb_app_reload_ack},
      {"hn:os/app", "publish_values", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32, true,
       cb_app_publish_values},
      {"hn:os/app", "publish_dump", {WASM_I32, WASM_I32, 0, 0}, 2, WASM_I32, true,
       cb_app_publish_dump},
      {"hn:os/text", "available", {0, 0, 0, 0}, 0, WASM_I32, true,
       cb_text_available},
      {"hn:os/text", "shape",
       {WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32,
        WASM_I32, WASM_I32, 0, 0, 0},
       9, WASM_I32, true, cb_text_shape},
      {"hn:os/text", "raster_glyph",
       {WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, 0, 0, 0}, 5,
       WASM_I32, true, cb_text_raster_glyph},
      {"hn:os/system", "request",
       {WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, WASM_I32, 0, 0, 0,
        0, 0, 0},
       6, WASM_I32, true, cb_system_request},
      {"hn:os/system", "set_policy",
       {WASM_I32, WASM_I32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 2, WASM_I32, true,
       cb_system_set_policy},
      {"hn:os/system", "set_policy_token", {WASM_I32, WASM_I32, WASM_I32, WASM_I32}, 4,
       WASM_I32, true, cb_system_set_policy_token},
      {"hn:os/net", "connect",
       {WASM_I32, WASM_I32, WASM_I32, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 3, WASM_I32,
       true, cb_net_connect},
      {"hn:os/net", "tls_connect", {WASM_I32, WASM_I32, WASM_I32, 0}, 3, WASM_I32,
       true, cb_net_tls_connect},
      {"hn:os/net", "gunzip", {WASM_I32, WASM_I32, WASM_I32, WASM_I32}, 4, WASM_I32,
       true, cb_net_gunzip},
      {"hn:os/net", "read",
       {WASM_I32, WASM_I32, WASM_I32, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 3, WASM_I32,
       true, cb_net_read},
      {"hn:os/net", "read_nb", {WASM_I32, WASM_I32, WASM_I32, 0}, 3, WASM_I32,
       true, cb_net_read_nb},
      {"hn:os/net", "write",
       {WASM_I32, WASM_I32, WASM_I32, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 3, WASM_I32,
       true, cb_net_write},
      {"hn:os/net", "close",
       {WASM_I32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, 1, WASM_I32, false,
       cb_net_close},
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
  pthread_t epoch_tid;
  bool epoch_thread_started = false;
  st->epoch_stop = false;
  if (st->exec_budget_ms > 0) {
    refresh_epoch_deadline(st);
    if (pthread_create(&epoch_tid, NULL, epoch_ticker_main, st) == 0) epoch_thread_started = true;
  }
  t0 = now_ns();
  werr = wasmtime_func_call(ctx, &start.of.func, NULL, 0, NULL, 0, &trap);
  if (epoch_thread_started) {
    st->epoch_stop = true;
    pthread_join(epoch_tid, NULL);
  }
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
  for (int i = 1; i <= HN_NET_MAX_FDS; i++) {
    if (st->net_fds[i] >= 0) {
      close(st->net_fds[i]);
      st->net_fds[i] = -1;
    }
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
    if (st->frame_fnv_stale && st->frame) {
    st->frame_fnv = fnv1a64(st->frame, st->frame_len);
    st->frame_fnv_stale = false;
  }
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
           "present_bytes=%llu avg_present_ms=%.4f avg_win_present_ms=%.4f\n",
           st->present_calls, st->present_errors, st->present_copy_ms,
           (unsigned long long)st->present_bytes_total,
           st->present_calls > 0
               ? st->present_copy_ms / (double)st->present_calls
               : 0.0, st->win_present_timed > 0 ? st->win_present_ms_total / st->win_present_timed : 0.0);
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
  if (getenv("HN_SYS_POLICY")) sys_base_set(getenv("HN_SYS_POLICY"));
  if (getenv("HN_MAX_MEMORY_MB")) setenv("HN_MAX_MEMORY_MB", getenv("HN_MAX_MEMORY_MB"), 1);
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
  free(st.owned_page_path);
  free(st.owned_extra_css);
  return rc;
}

#ifndef HN_HOST_NO_MAIN
int main(int argc, char **argv) { return hn_host_main(argc, argv); }
#endif
