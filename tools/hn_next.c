/*
 * hn_next.c — 新引擎（MoonBit/wasm + Python supervisor daemon）的原生 `hn` CLI。
 *
 * 零第三方依赖、纯 POSIX + Unix socket JSON-lines；不内嵌 HTML/CSS 语义。
 * 通过 socket 与 daemon 通信；daemon 未运行时先执行 `hn daemon start`（显式启动，
 * 不会自动拉起），它会从发行包内的 share/hn/engine.wasm 与 libexec/hn/daemon.py 启动 daemon。
 *
 * 用法：
 *   hn daemon start [--socket PATH]
 *   hn daemon stop  [--socket PATH]
 *   hn ping | list
 *   hn open <id> <file.html> [--window] [--w N] [--h N] [--css f.css]
 *   hn open - --id <id> < file.html
 *   hn update <id> <file.html> [--css f.css]
 *   hn close <id>
 *   hn text <id> [--element id] | hn dump <id>
 *   hn event <id> --kind click --target id [--x N --y N] [--dx N --dy N] [--value V]
 *   hn shot <id> <out.png>
 *   hn a2ui <messages.json>        # 发送 A2UI v0.9.1 JSON 数组或单对象
 *   hn a2ui-poll                   # 拉取客户端回传的 action 消息
 */
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <libgen.h>
#include <limits.h>
#include <pwd.h>

static void json_escape(const char *s, char *out, size_t cap) {
  size_t o = 0;
  if (!s) { if (cap) out[0] = 0; return; }
  for (const unsigned char *p = (const unsigned char *)s; *p && o + 6 < cap; p++) {
    if (*p == '"' || *p == '\\') { out[o++] = '\\'; out[o++] = (char)*p; }
    else if (*p == '\n') { out[o++] = '\\'; out[o++] = 'n'; }
    else if (*p == '\r') { out[o++] = '\\'; out[o++] = 'r'; }
    else if (*p == '\t') { out[o++] = '\\'; out[o++] = 't'; }
    else if (*p < 0x20) {
      /* Other JSON-forbidden control bytes -> \u00XX (worst case 6 bytes per input byte). */
      static const char hex[] = "0123456789abcdef";
      out[o++] = '\\'; out[o++] = 'u'; out[o++] = '0'; out[o++] = '0';
      out[o++] = hex[(*p >> 4) & 0xF]; out[o++] = hex[*p & 0xF];
    }
    else out[o++] = (char)*p;
  }
  out[o] = 0;
}

static int sock_connect(const char *path) {
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return -1;
  struct sockaddr_un addr;
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  if (strlen(path) >= sizeof(addr.sun_path)) { close(fd); return -1; }
  strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
  if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) { close(fd); return -1; }
  return fd;
}

static char *rpc(const char *sock_path, const char *req) {
  int fd = sock_connect(sock_path);
  if (fd < 0) return NULL;
  size_t len = strlen(req);
  /* Large pages can produce multi-MB requests: loop until every byte is written. */
  size_t off = 0;
  while (off < len) {
    ssize_t w = write(fd, req + off, len - off);
    if (w <= 0) { close(fd); return NULL; }
    off += (size_t)w;
  }
  if (write(fd, "\n", 1) != 1) { close(fd); return NULL; }
  size_t cap = 65536, n = 0;
  char *buf = (char *)malloc(cap);
  if (!buf) { close(fd); return NULL; }
  for (;;) {
    if (n + 4096 >= cap) {
      cap *= 2;
      char *nb = (char *)realloc(buf, cap);
      if (!nb) break;
      buf = nb;
    }
    ssize_t r = read(fd, buf + n, cap - n - 1);
    if (r <= 0) break;
    n += (size_t)r;
    buf[n] = 0;
    if (memchr(buf, '\n', n)) break;
  }
  close(fd);
  while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) buf[--n] = 0;
  return buf;
}

static char *read_file(const char *path, size_t *out_len) {
  if (strcmp(path, "-") != 0) {
    struct stat st;
    if (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) return NULL; /* don't open an empty dir page */
  }
  FILE *f = strcmp(path, "-") == 0 ? stdin : fopen(path, "rb");
  if (!f) return NULL;
  size_t cap = 8192, n = 0;
  char *b = (char *)malloc(cap + 1);
  if (!b) { if (f != stdin) fclose(f); return NULL; }
  for (;;) {
    if (n == cap) { cap *= 2; char *nb = (char *)realloc(b, cap + 1); if (!nb) { free(b); if (f != stdin) fclose(f); return NULL; } b = nb; }
    size_t r = fread(b + n, 1, cap - n, f);
    n += r;
    if (r == 0) {
      if (ferror(f)) { free(b); if (f != stdin) fclose(f); return NULL; }
      break;
    }
  }
  b[n] = 0;
  if (f != stdin) fclose(f);
  *out_len = n;
  return b;
}

/* Numeric CLI flags are spliced into JSON: validate and canonicalize them so a bad value
 * gives a clear error, and forms like +5 / 0300 / .5 (valid to strtol/strtod but invalid
 * JSON numbers) are emitted as plain JSON numbers. Also blocks field injection via --w. */
static int canon_num(const char *s, char *out, size_t cap) {
  if (!s || !*s) return 0;
  char *end = NULL;
  errno = 0;
  double v = strtod(s, &end);
  if (!(end && *end == 0 && errno == 0 && v == v && v > -1e18 && v < 1e18)) return 0;
  snprintf(out, cap, "%.17g", v);
  return 1;
}

static int canon_pos_int(const char *s, char *out, size_t cap) {
  if (!s || !*s) return 0;
  char *end = NULL;
  errno = 0;
  long v = strtol(s, &end, 10);
  if (!(end && *end == 0 && errno == 0 && v > 0 && v <= 100000)) return 0;
  snprintf(out, cap, "%ld", v);
  return 1;
}

static void usage(void) {
  fprintf(stderr,
    "hn — html-native (MoonBit/wasm engine) CLI\n"
    "  hn daemon start [--socket S]          start daemon in background\n"
    "  hn daemon stop  [--socket S]          stop daemon at socket S\n"
    "  hn ping | list\n"
    "  hn open <id> <file.html|-> [--id ID] [--app-root DIR] [--window] [--w N] [--h N] [--css f.css]\n"
    "  hn update <id> <file.html|-> [--css f.css]\n"
    "  hn close <id>\n"
    "  hn text <id> [--element id] | hn dump <id>\n"
    "  hn event <id> --kind click --target id [--x N --y N] [--dx N --dy N] [--value V]\n"
    "  hn shot <id> <out.png>\n"
    "  hn a2ui <messages.json|-> | hn a2ui-poll\n");
}

static const char *opt_arg(int argc, char **argv, const char *name, const char *def) {
  for (int i = 2; i < argc - 1; i++) if (strcmp(argv[i], name) == 0) return argv[i + 1];
  return def;
}

/* Positional args of open/update, skipping flags and their values (so `open - --id x` and
 * `open page --id x` both work instead of treating "--id" as the file name). */
static int collect_positionals(int argc, char **argv, const char **pos, int max_pos) {
  int n = 0;
  for (int i = 2; i < argc; i++) {
    if (strcmp(argv[i], "--window") == 0) continue;
    if (strcmp(argv[i], "--id") == 0 || strcmp(argv[i], "--w") == 0 ||
        strcmp(argv[i], "--h") == 0 || strcmp(argv[i], "--css") == 0 ||
        strcmp(argv[i], "--app-root") == 0 || strcmp(argv[i], "--socket") == 0) {
      i++;
      continue;
    }
    if (n < max_pos) pos[n++] = argv[i];
  }
  return n;
}

int main(int argc, char **argv) {
  if (argc < 2) { usage(); return 2; }
  if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "help") == 0) {
    usage();
    return 0;
  }
  const char *home = getenv("HOME");
  if (!home) { struct passwd *pw = getpwuid(getuid()); home = pw ? pw->pw_dir : "/tmp"; }
  char def_sock[PATH_MAX];
  snprintf(def_sock, sizeof(def_sock), "%s/.html-native/hn.sock", home);
  /* Precedence: explicit --socket > HN_SOCKET env > default. */
  const char *sock = opt_arg(argc, argv, "--socket", NULL);
  if (!sock || !*sock) sock = getenv("HN_SOCKET");
  if (!sock || !*sock) sock = def_sock;

  /* Resolve own directory for bundled daemon/wasm. */
  char self_dir[PATH_MAX];
  char exe[PATH_MAX];
  if (realpath(argv[0], exe)) {
    char *d = dirname(exe);
    snprintf(self_dir, sizeof(self_dir), "%s", d);
  } else {
    getcwd(self_dir, sizeof(self_dir));
  }

  if (strcmp(argv[1], "daemon") == 0) {
    const char *sub = argc > 2 ? argv[2] : "";
    if (strcmp(sub, "start") == 0) {
      if (sock_connect(sock) >= 0) {
        char *r = rpc(sock, "{\"op\":\"ping\"}");
        if (r) { printf("%s\n", r); free(r); return 0; }
      }
      char daemon_py[PATH_MAX];
      snprintf(daemon_py, sizeof(daemon_py), "%s/../libexec/hn/spikes/daemon/daemon.py", self_dir);
      if (access(daemon_py, R_OK) != 0) {
        fprintf(stderr, "hn: bundled daemon.py not found at %s\n", daemon_py);
        return 1;
      }
      char parent[PATH_MAX];
      snprintf(parent, sizeof(parent), "%s", sock);
      char *slash = strrchr(parent, '/');
      if (slash) {
        *slash = 0;
        mkdir(parent[0] ? parent : "/", 0700);
      } else {
        snprintf(parent, sizeof(parent), "."); /* relative socket name in cwd */
      }
      unlink(sock);
      char logp[PATH_MAX];
      snprintf(logp, sizeof(logp), "%s/daemon.log", parent[0] ? parent : "/tmp");
      pid_t pid = fork();
      if (pid < 0) { perror("fork"); return 1; }
      if (pid == 0) {
        setsid();
        int fd = open(logp, O_WRONLY | O_CREAT | O_APPEND, 0600);
        if (fd >= 0) { dup2(fd, 1); dup2(fd, 2); close(fd); }
        int dn = open("/dev/null", O_RDONLY);
        if (dn >= 0) { dup2(dn, 0); close(dn); }
        char host_arg[PATH_MAX], eng_arg[PATH_MAX];
        snprintf(host_arg, sizeof(host_arg), "%s/hn-host", self_dir);
        snprintf(eng_arg, sizeof(eng_arg), "%s/../share/hn/engine.wasm", self_dir);
        char py[64] = "python3";
        const char *env_py = getenv("HN_PYTHON");
        char *args[16];
        int k = 0;
        args[k++] = (char *)(env_py && *env_py ? env_py : py);
        args[k++] = (char *)daemon_py;
        args[k++] = "--socket"; args[k++] = (char *)sock;
        args[k++] = "--app-root"; args[k++] = (char *)self_dir;
        args[k] = NULL;
        setenv("HN_HOST", host_arg, 1);
        setenv("HN_ENGINE", eng_arg, 1);
        setenv("HN_DAEMON_SOCKET", sock, 1);
        /* Keep the install tree read-only friendly: don't write __pycache__ next to daemon.py. */
        setenv("PYTHONDONTWRITEBYTECODE", "1", 0);
        execvp(args[0], args);
        _exit(127);
      }
      for (int i = 0; i < 100; i++) {
        usleep(50000);
        if (access(sock, F_OK) == 0) {
          char *r = rpc(sock, "{\"op\":\"ping\"}");
          if (r) { printf("daemon started: %s\n", r); free(r); return 0; }
        }
      }
      fprintf(stderr, "hn: daemon failed to become ready (see %s)\n", logp);
      return 1;
    } else if (strcmp(sub, "stop") == 0) {
      char *r = rpc(sock, "{\"op\":\"shutdown\"}");
      if (!r) { printf("daemon not running\n"); return 0; }
      free(r);
      for (int i = 0; i < 40 && access(sock, F_OK) == 0; i++) usleep(50000);
      printf("daemon stopped\n");
      return 0;
    }
    fprintf(stderr, "unknown daemon subcommand\n");
    return 2;
  }

  char req[262144];
  char *resp = NULL;
  const char *cmd = argv[1];
  if (strcmp(cmd, "ping") == 0) {
    resp = rpc(sock, "{\"op\":\"ping\"}");
  } else if (strcmp(cmd, "list") == 0) {
    resp = rpc(sock, "{\"op\":\"list\"}");
  } else if (strcmp(cmd, "open") == 0 || strcmp(cmd, "update") == 0) {
    const char *pos[4];
    int npos = collect_positionals(argc, argv, pos, 4);
    const char *id = opt_arg(argc, argv, "--id", NULL);
    const char *file = NULL;
    if (npos >= 2) {
      if (!id) id = pos[0];
      file = pos[1];
    } else if (npos == 1) {
      file = pos[0];
    }
    if (!file || !id || !*id) { usage(); return 2; }
    char id_e[256]; json_escape(id, id_e, sizeof(id_e));
    size_t hlen = 0;
    char *html = read_file(file, &hlen);
    if (!html) { fprintf(stderr, "hn: cannot read %s\n", file); return 1; }
    /* Worst case: every input byte becomes a 6-byte \u00XX escape. */
    size_t hesc_cap = hlen * 6 + 16;
    char *hesc = (char *)malloc(hesc_cap);
    if (!hesc) { free(html); fprintf(stderr, "hn: out of memory reading %s\n", file); return 1; }
    json_escape(html, hesc, hesc_cap);
    const char *w = opt_arg(argc, argv, "--w", NULL);
    const char *h = opt_arg(argc, argv, "--h", NULL);
    char wbuf[32], hbuf[32];
    if (w) {
      if (!canon_pos_int(w, wbuf, sizeof(wbuf))) { fprintf(stderr, "hn: --w expects a positive integer (got '%s')\n", w); return 2; }
      w = wbuf;
    }
    if (h) {
      if (!canon_pos_int(h, hbuf, sizeof(hbuf))) { fprintf(stderr, "hn: --h expects a positive integer (got '%s')\n", h); return 2; }
      h = hbuf;
    }
    const char *css = opt_arg(argc, argv, "--css", NULL);
    int win = 0;
    for (int i = 2; i < argc; i++) if (strcmp(argv[i], "--window") == 0) win = 1;
    /* Asset base (app_root): explicit --app-root wins; otherwise a page opened from a file uses its
     * own directory, so relative <link href="local.css"> / images resolve like a browser. Stdin
     * pages ("-") keep the daemon default (bundle dir). */
    char app_root_buf[PATH_MAX];
    const char *app_root = opt_arg(argc, argv, "--app-root", NULL);
    if (app_root && app_root[0] != '/') {
      char rp[PATH_MAX];
      if (realpath(app_root, rp)) { /* host cwd differs from ours: make it absolute */
        snprintf(app_root_buf, sizeof(app_root_buf), "%s", rp);
        app_root = app_root_buf;
      }
    }
    if (!app_root && strcmp(file, "-") != 0 && strcmp(cmd, "open") == 0) {
      char rp[PATH_MAX];
      if (realpath(file, rp)) {
        char *d = dirname(rp);
        snprintf(app_root_buf, sizeof(app_root_buf), "%s", d);
        app_root = app_root_buf;
      }
    }
    char extra[8192] = "";
    size_t eo = 0;
    if (w) eo += snprintf(extra + eo, sizeof(extra) - eo, ",\"w\":%s", w);
    if (h) eo += snprintf(extra + eo, sizeof(extra) - eo, ",\"h\":%s", h);
    if (win) eo += snprintf(extra + eo, sizeof(extra) - eo, ",\"window\":1");
    if (css) { char ce[2048]; json_escape(css, ce, sizeof(ce)); eo += snprintf(extra + eo, sizeof(extra) - eo, ",\"css_path\":\"%s\"", ce); }
    if (app_root && strcmp(cmd, "open") == 0) {
      char ae[PATH_MAX * 2 + 16]; json_escape(app_root, ae, sizeof(ae));
      eo += snprintf(extra + eo, sizeof(extra) - eo, ",\"app_root\":\"%s\"", ae);
    }
    /* Dynamic request buffer: a fixed 256KB buffer silently truncated larger pages into invalid JSON. */
    size_t req_cap = strlen(hesc) + strlen(id_e) + strlen(extra) + 256;
    char *req_dyn = (char *)malloc(req_cap);
    if (req_dyn) {
      if (strcmp(cmd, "open") == 0)
        snprintf(req_dyn, req_cap, "{\"op\":\"open\",\"id\":\"%s\",\"html\":\"%s\"%s}", id_e, hesc, extra);
      else
        snprintf(req_dyn, req_cap, "{\"op\":\"update\",\"id\":\"%s\",\"html\":\"%s\"%s}", id_e, hesc, extra);
    }
    free(html); free(hesc);
    if (!req_dyn) { fprintf(stderr, "hn: out of memory building request\n"); return 1; }
    resp = rpc(sock, req_dyn);
    free(req_dyn);
  } else if (strcmp(cmd, "close") == 0 || strcmp(cmd, "dump") == 0 || strcmp(cmd, "stats") == 0) {
    if (argc < 3) { usage(); return 2; }
    char ide[256]; json_escape(argv[2], ide, sizeof(ide));
    snprintf(req, sizeof(req), "{\"op\":\"%s\",\"id\":\"%s\"}", cmd, ide);
    resp = rpc(sock, req);
  } else if (strcmp(cmd, "text") == 0) {
    if (argc < 3) { usage(); return 2; }
    char ide[256]; json_escape(argv[2], ide, sizeof(ide));
    const char *el = opt_arg(argc, argv, "--element", NULL);
    if (el) { char ee[256]; json_escape(el, ee, sizeof(ee)); snprintf(req, sizeof(req), "{\"op\":\"text\",\"id\":\"%s\",\"element\":\"%s\"}", ide, ee); }
    else snprintf(req, sizeof(req), "{\"op\":\"text\",\"id\":\"%s\"}", ide);
    resp = rpc(sock, req);
  } else if (strcmp(cmd, "shot") == 0) {
    if (argc < 4) { usage(); return 2; }
    char ide[256], pe[1024]; json_escape(argv[2], ide, sizeof(ide)); json_escape(argv[3], pe, sizeof(pe));
    snprintf(req, sizeof(req), "{\"op\":\"shot\",\"id\":\"%s\",\"path\":\"%s\"}", ide, pe);
    resp = rpc(sock, req);
  } else if (strcmp(cmd, "event") == 0) {
    if (argc < 3) { usage(); return 2; }
    char ide[256], kind[64], tgt[256], ve[1024]; ide[0] = kind[0] = tgt[0] = ve[0] = 0;
    json_escape(argv[2], ide, sizeof(ide));
    json_escape(opt_arg(argc, argv, "--kind", "click"), kind, sizeof(kind));
    json_escape(opt_arg(argc, argv, "--target", ""), tgt, sizeof(tgt));
    json_escape(opt_arg(argc, argv, "--value", ""), ve, sizeof(ve));
    const char *x = opt_arg(argc, argv, "--x", "0"), *y = opt_arg(argc, argv, "--y", "0");
    const char *dx = opt_arg(argc, argv, "--dx", "0"), *dy = opt_arg(argc, argv, "--dy", "0");
    char xb[64], yb[64], dxb[64], dyb[64];
    if (!canon_num(x, xb, sizeof(xb)) || !canon_num(y, yb, sizeof(yb)) ||
        !canon_num(dx, dxb, sizeof(dxb)) || !canon_num(dy, dyb, sizeof(dyb))) {
      fprintf(stderr, "hn: event --x/--y/--dx/--dy expect numbers\n");
      return 2;
    }
    x = xb; y = yb; dx = dxb; dy = dyb;
    snprintf(req, sizeof(req), "{\"op\":\"event\",\"id\":\"%s\",\"kind\":\"%s\",\"target\":\"%s\",\"x\":%s,\"y\":%s,\"dx\":%s,\"dy\":%s,\"value\":\"%s\"}", ide, kind, tgt, x, y, dx, dy, ve);
    resp = rpc(sock, req);
  } else if (strcmp(cmd, "a2ui") == 0) {
    if (argc < 3) { usage(); return 2; }
    size_t blen = 0;
    char *b = read_file(argv[2], &blen);
    if (!b) { perror("read a2ui file"); return 1; }
    /* The daemon protocol is one JSON object per line. Message files are commonly pretty-printed
     * or newline-terminated; raw CR/LF cannot occur inside JSON strings, so strip them before
     * embedding the document (otherwise the request is truncated at the first newline). */
    char *compact = (char *)malloc(blen + 1);
    if (!compact) { free(b); fprintf(stderr, "hn: out of memory\n"); return 1; }
    size_t start = 0;
    if (blen >= 3 && (unsigned char)b[0] == 0xEF && (unsigned char)b[1] == 0xBB &&
        (unsigned char)b[2] == 0xBF) {
      start = 3; /* skip a UTF-8 BOM (common in files saved on Windows editors) */
    }
    size_t cn = 0;
    for (size_t i = start; i < blen; i++) {
      if (b[i] == '\n' || b[i] == '\r') continue;
      compact[cn++] = b[i];
    }
    compact[cn] = 0;
    size_t k0 = 0; while (k0 < cn && (compact[k0] == ' ' || compact[k0] == '\t')) k0++;
    char *req_dyn = (char *)malloc(cn + 64);
    if (!req_dyn) { free(b); free(compact); fprintf(stderr, "hn: out of memory\n"); return 1; }
    if (k0 < cn && compact[k0] == '[')
      snprintf(req_dyn, cn + 64, "{\"op\":\"a2ui\",\"messages\":%s}", compact);
    else
      snprintf(req_dyn, cn + 64, "{\"op\":\"a2ui\",\"message\":%s}", compact);
    resp = rpc(sock, req_dyn);
    free(b); free(compact); free(req_dyn);
  } else if (strcmp(cmd, "a2ui-poll") == 0) {
    resp = rpc(sock, "{\"op\":\"a2ui_poll\"}");
  } else {
    usage();
    return 2;
  }

  if (!resp) {
    fprintf(stderr, "hn: daemon not responding on %s (run `hn daemon start`)\n", sock);
    return 1;
  }
  printf("%s\n", resp);
  int ok = strstr(resp, "\"ok\":true") != NULL || strcmp(cmd, "list") == 0 || strcmp(cmd, "ping") == 0;
  free(resp);
  return ok ? 0 : 1;
}
