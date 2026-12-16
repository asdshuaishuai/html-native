/*
 * hn_host.c — Phase 0 thin host for the MoonBit/wasm hn engine.
 *
 * Loads a wasm32-wasi command module (`_start`), wires WASI preview1 + the
 * hn:os Phase 0 imports through the Wasmtime C API, and renders the frame
 * submitted via `hn:os/frame.present` to PNG (libpng) or PPM.
 *
 * ABI implemented (engine/README.md + docs/phase0-host-spike.md):
 *   hn:os/app   page(out_ptr, out_cap) -> i32
 *   hn:os/app   asset(name_ptr, name_len, out_ptr, out_cap) -> i32
 *   hn:os/app   width() -> i32
 *   hn:os/app   height() -> i32
 *   hn:os/diag  log(ptr, len) -> ()
 *   hn:os/frame present(width, height, rgba_ptr, rgba_len) -> i32
 *   hn:os/time  now_ms() -> i64
 *   hn:os/event poll(timeout_ms) -> i32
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
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <libgen.h>
#include <png.h>
#include <wasmtime.h>
#include <wasi.h>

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

typedef struct {
  /* options */
  const char *wasm_path;
  const char *page_path;
  const char *html;
  const char *app_root;
  const char *out_path;
  bool bench;
  bool headless;
  bool verbose;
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
  if (st->frame_count >= st->frames) {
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
          "                      (default %d; only the last frame is written)\n"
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
  if (st->frames < 1) {
    fprintf(stderr, "[host] --frames must be >= 1\n");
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
  fprintf(stderr, "[host] viewport=%dx%d frames=%d timeout_ms=%lld headless=%s\n",
          st->width, st->height, st->frames, (long long)st->timeout_ms,
          "yes");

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
    wasm_valkind_t params[4];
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
    printf("[bench] host=%s host_bytes=%zu\n", st->headless ? "headless" : "?",
           host_bytes);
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
  return rc;
}

#ifndef HN_HOST_NO_MAIN
int main(int argc, char **argv) { return hn_host_main(argc, argv); }
#endif
