/*
 * hn_platform_os_macos.c — macOS implementation of hn_platform_os.h.
 *
 * Uses only system facilities shipped with macOS (no third-party deps):
 *   sysctlbyname   memory statistics
 *   pmset          battery percentage
 *   pbcopy/pbpaste clipboard
 *   /usr/bin/open  URL launching
 *   osascript      desktop notification
 */
#include "hn_platform_os.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <sys/resource.h>

extern int sysctlbyname(const char *, void *, size_t *, const void *, size_t);

/* pclose wrapper tolerant of SIGCHLD=SIG_IGN: the kernel auto-reaps popen
 * children, making pclose's waitpid return ECHILD. Treat that as clean exit
 * since the pipe was already drained. */
static int pclose_pipe(FILE *f) {
  if (!f) return -1;
  errno = 0;
  int rc = pclose(f);
  if (rc == -1 && errno == ECHILD) return 0;
  return rc;
}

long hn_os_mem_used_mb(void) {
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
}

long hn_os_mem_total_mb(void) {
  uint64_t v = 0;
  size_t sz = sizeof(v);
  if (sysctlbyname("hw.memsize", &v, &sz, NULL, 0) != 0) return 0;
  return (long)(v / 1048576);
}

int hn_os_battery_pct(void) {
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
}

int hn_os_clip_set(const char *text) {
  FILE *f = popen("pbcopy", "w");
  if (!f) return 0;
  size_t n = strlen(text);
  int ok = (n == 0 || fwrite(text, 1, n, f) == n);
  if (pclose_pipe(f) != 0) ok = 0;
  return ok;
}

void hn_os_clip_get(char *out, size_t cap) {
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

int hn_os_open_url(const char *url) {
  pid_t pid = fork();
  if (pid == 0) {
    execl("/usr/bin/open", "open", url, (char *)NULL);
    _exit(127);
  }
  if (pid < 0) return 0;
  fprintf(stderr, "[hn:os] system.open: launched %s (pid=%d)\n", url, (int)pid);
  return 1;
}

int hn_os_notify(const char *title, const char *text) {
  /* Escape backslashes and double quotes for AppleScript literals. */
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
  snprintf(script, sizeof(script),
           "display notification \"%s\" with title \"%s\"", te, he);
  pid_t pid = fork();
  if (pid == 0) {
    execl("/usr/bin/osascript", "osascript", "-e", script, (char *)NULL);
    _exit(127);
  }
  if (pid < 0) return 0;
  return 1;
}

int hn_os_self_exe_path(char *out, size_t cap) {
  char exe[PATH_MAX];
  uint32_t sz = (uint32_t)sizeof(exe);
  if (_NSGetExecutablePath(exe, &sz) != 0) return 0;
  char real[PATH_MAX];
  if (!realpath(exe, real)) return 0;
  snprintf(out, cap, "%s", real);
  return 1;
}

size_t hn_os_rss_kb(void) {
  struct rusage ru;
  if (getrusage(RUSAGE_SELF, &ru) != 0) return 0;
  return (size_t)ru.ru_maxrss / 1024; /* macOS reports bytes */
}
