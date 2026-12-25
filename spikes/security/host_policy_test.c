#define HN_HOST_NO_MAIN
#include "../../host/hn_host.c"
#include <assert.h>
int main(void) {
  const char *html = "<html><head>"
    "<meta name='hn-system' content='host,uptime'>"
    "<meta name='hn-kv' content='deny'>"
    "<meta name='hn-clipboard' content='deny'>"
    "</head><body></body></html>";
  manifest_policy_load(html);
  assert(manifest_policy_deny_reason("host") == NULL);
  assert(manifest_policy_deny_reason("uptime?x=1") == NULL);
  assert(manifest_policy_deny_reason("memory") != NULL);
  assert(manifest_policy_deny_reason("store/get?key=a") != NULL);
  assert(manifest_policy_deny_reason("clipboard/get") != NULL);
  assert(manifest_policy_deny_reason("notify?text=hi") != NULL);
  /* Guest calling sys_policy_set("*") must NOT bypass manifest deny: */
  sys_base_mode = 1;
  sys_policy_set("*");
  assert(sys_policy_allows("store/get?key=a")); /* base policy allows, then manifest still denies */
  assert(manifest_policy_deny_reason("store/get?key=a") != NULL);

  /* deny all */
  manifest_policy_load("<meta name=\"hn-system\" content=\"deny\">");
  assert(manifest_policy_deny_reason("host") != NULL);
  /* reload to permissive restores */
  manifest_policy_load("<body>no meta</body>");
  assert(manifest_policy_deny_reason("store/get") == NULL);
  printf("PASS host manifest policy unit test\n");
  return 0;
}
