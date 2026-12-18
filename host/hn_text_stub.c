/* hn_text_stub.c — no-text backend (non-macOS / unsupported). */
#include "hn_text.h"

int hn_text_available(void) { return 0; }
void hn_text_shutdown(void) {}

int32_t hn_text_shape(const uint8_t *text, int32_t text_len,
                      const uint8_t *family, int32_t family_len,
                      int32_t size_q8, int32_t weight, int32_t italic,
                      uint8_t *out, int32_t out_cap) {
  (void)text; (void)text_len; (void)family; (void)family_len; (void)size_q8;
  (void)weight; (void)italic; (void)out; (void)out_cap;
  return HN_TEXT_ERR_UNAVAILABLE;
}

int32_t hn_text_raster_glyph(int32_t font_id, int32_t glyph_id,
                             int32_t size_q8, uint8_t *out, int32_t out_cap) {
  (void)font_id; (void)glyph_id; (void)size_q8; (void)out; (void)out_cap;
  return HN_TEXT_ERR_UNAVAILABLE;
}
