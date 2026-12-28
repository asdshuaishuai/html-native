/*
 * hn_platform_os.h — platform OS services abstraction for the generic hn host.
 *
 * The generic host (hn_host.c) implements the wasm `hn:os` ABI and contains no
 * platform-specific system calls for OS services. These services live behind
 * this small interface:
 *
 *   hn_platform_os_macos.c  macOS: sysctl / pmset / pbcopy / open / osascript
 *   hn_platform_os_stub.c   portable fallback (services report "unavailable")
 *
 * Porting the host to another platform only requires implementing these
 * functions in a new file and linking it instead of the stub — hn_host.c and
 * the engine's hn:os ABI stay unchanged.  Window and text backends are
 * abstracted separately (hn_window.h / hn_text.h).
 */
#ifndef HN_PLATFORM_OS_H
#define HN_PLATFORM_OS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Memory usage / total size in MiB; 0 when unavailable. */
long hn_os_mem_used_mb(void);
long hn_os_mem_total_mb(void);

/* Battery charge percentage 0..100, or -1 when unavailable. */
int hn_os_battery_pct(void);

/* Clipboard (UTF-8 text). hn_os_clip_set returns 1 on success; hn_os_clip_get
 * NUL-terminates `out` and leaves it empty on failure. */
int hn_os_clip_set(const char *text);
void hn_os_clip_get(char *out, size_t cap);

/* Open an external URL (caller already validated the scheme allowlist).
 * Returns 1 if the request was dispatched to the platform handler. */
int hn_os_open_url(const char *url);

/* Show a desktop notification. Returns 1 if dispatched. */
int hn_os_notify(const char *title, const char *text);

/* Resolve the current executable's real path into `out` (NUL-terminated).
 * Returns 1 on success. Used to locate bundled wasm/fonts relative to the exe. */
int hn_os_self_exe_path(char *out, size_t cap);

/* Peak resident set size in KiB; 0 when unavailable. */
size_t hn_os_rss_kb(void);

#ifdef __cplusplus
}
#endif

#endif /* HN_PLATFORM_OS_H */
