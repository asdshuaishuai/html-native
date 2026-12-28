/*
 * hn_platform_os_stub.c — portable fallback implementation of hn_platform_os.h.
 *
 * Used on non-macOS hosts (and with HN_FORCE_STUB=1 portable host builds):
 * OS services report "unavailable" instead of shelling out to platform tools.
 * The engine's hn:os ABI stays fully functional (sys:// routes return their
 * documented unavailable fragments).
 */
#include "hn_platform_os.h"

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

long hn_os_mem_used_mb(void) { return 0; }
long hn_os_mem_total_mb(void) { return 0; }

int hn_os_battery_pct(void) { return -1; }

int hn_os_clip_set(const char *text) {
  (void)text;
  return 0;
}

void hn_os_clip_get(char *out, size_t cap) {
  if (out && cap > 0) out[0] = 0;
}

int hn_os_open_url(const char *url) {
  (void)url;
  return 0;
}

int hn_os_notify(const char *title, const char *text) {
  (void)title;
  (void)text;
  return 0;
}

int hn_os_self_exe_path(char *out, size_t cap) {
  char exe[PATH_MAX];
  ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (n <= 0) return 0;
  exe[n] = 0;
  char real[PATH_MAX];
  if (!realpath(exe, real)) return 0;
  snprintf(out, cap, "%s", real);
  return 1;
}

size_t hn_os_rss_kb(void) {
  struct rusage ru;
  if (getrusage(RUSAGE_SELF, &ru) != 0) return 0;
  return (size_t)ru.ru_maxrss; /* Linux reports KiB */
}
