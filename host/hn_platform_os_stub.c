/*
 * hn_platform_os_stub.c — portable fallback implementation of hn_platform_os.h.
 *
 * Used on non-macOS hosts (and with HN_FORCE_STUB=1 portable host builds):
 * OS services report "unavailable" instead of shelling out to platform tools.
 * The engine's hn:os ABI stays fully functional (sys:// routes return their
 * documented unavailable fragments).
 */
#include "hn_platform_os.h"

#include <string.h>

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
