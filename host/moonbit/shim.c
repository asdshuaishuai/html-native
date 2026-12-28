// MoonBit native host bridge.
//
// Includes the shared C host implementation without its standalone main(),
// reads the process argv from the OS (macOS: _NSGetArgc/_NSGetArgv), and
// exposes a single C entry point that MoonBit main() calls via extern "C".

#define HN_HOST_NO_MAIN
#include "../hn_host.c"

#ifdef __APPLE__
/* M1 native window backend (Cocoa through the Objective-C runtime). */
#include "../hn_window_macos.c"
/* M2 host text backend (CoreText). */
#include "../hn_text_macos.c"
/* Platform OS services (memory/battery/clipboard/open/notify). */
#include "../hn_platform_os_macos.c"
#else
#include "../hn_window_stub.c"
#include "../hn_text_stub.c"
#include "../hn_platform_os_stub.c"
#endif

#ifdef __APPLE__
#include <crt_externs.h>

int hn_host_entry(void) {
  int argc = *_NSGetArgc();
  char **argv = *_NSGetArgv();
  return hn_host_main(argc, argv);
}
#else
int hn_host_entry(void) {
  fprintf(stderr,
          "[host] MoonBit native entry reads argv via _NSGetArgc on macOS only; "
          "use host/build/hn-host (C host) on this platform\n");
  return 2;
}
#endif
