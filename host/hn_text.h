/*
 * hn_text.h — M2 host text backend interface for the hn host (hn:os ABI v0.3).
 *
 * The host (`hn_host.c`) implements the `hn:os/text` ABI (engine/README.md,
 * "hn:os ABI v0.3") on top of this small backend:
 *
 *   hn_text_macos.c   macOS: CoreText + CoreGraphics (plain C, no .m; linked
 *                     -framework CoreText -framework CoreFoundation)
 *   hn_text_stub.c    everywhere else: available() == 0, shape/raster == -1
 *
 * All text is UTF-8. Sizes are q8 = pixels * 256 (floored). Return codes
 * (engine/README.md): > 0 bytes written, -1 unavailable, -2 bad argument or
 * buffer, -3 internal error. The host callbacks validate guest memory ranges
 * and pass a pointer/cap here; the backend checks `out_cap` against the exact
 * required size and returns -2 without writing partial output when too small.
 *
 * Output layouts (little-endian, engine/README.md):
 *   shape:        32 B header + glyph_count * 24 B
 *                 header: glyph_count, ascent_q8, descent_q8, line_gap_q8,
 *                         total_advance_q8, flags(=0), reserved, reserved
 *                 glyph:  glyph_id, font_id, advance_q8, x_offset_q8,
 *                         y_offset_q8, cluster
 *   raster_glyph: 16 B header + width * height alpha bytes
 *                 header: width, height, bearing_x, bearing_y
 *
 * The backend owns the font handle table: `font_id`s are stable across shape
 * and raster_glyph calls until hn_text_shutdown().
 */
#ifndef HN_TEXT_H
#define HN_TEXT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Return codes of the hn:os/text functions (negative = error). */
#define HN_TEXT_ERR_UNAVAILABLE (-1)
#define HN_TEXT_ERR_BAD_ARG (-2)
#define HN_TEXT_ERR_INTERNAL (-3)

#define HN_TEXT_SHAPE_HEADER 32
#define HN_TEXT_GLYPH_RECORD 24
#define HN_TEXT_RASTER_HEADER 16

/* Sanity bounds; out-of-range arguments return HN_TEXT_ERR_BAD_ARG. */
#define HN_TEXT_MAX_TEXT_BYTES (1024u * 1024u)
#define HN_TEXT_MAX_FAMILY_BYTES 4096u
#define HN_TEXT_MIN_SIZE_Q8 1
#define HN_TEXT_MAX_SIZE_Q8 (1024 * 256)
#define HN_TEXT_MIN_WEIGHT 100
#define HN_TEXT_MAX_WEIGHT 900
#define HN_TEXT_MAX_FONTS 4096
#define HN_TEXT_MAX_GLYPH_DIM 4096
#define HN_TEXT_MAX_GLYPH_PIXELS (16u * 1024u * 1024u)

/* 1 when this build has a real text backend (macOS CoreText), 0 for the stub. */
int hn_text_available(void);

/* Shape one line of UTF-8 text and write the ABI v0.3 output to `out`.
 * `family` is a comma-separated CSS-like family list (may be NULL/0 bytes;
 * quoted names and generic keywords are accepted). `out_cap` is the capacity
 * in bytes of `out`. Returns bytes written or a negative HN_TEXT_ERR_* code. */
int32_t hn_text_shape(const uint8_t *text, int32_t text_len,
                      const uint8_t *family, int32_t family_len,
                      int32_t size_q8, int32_t weight, int32_t italic,
                      uint8_t *out, int32_t out_cap);

/* Rasterize one glyph (`font_id` from a previous shape) into an alpha
 * coverage bitmap. Returns bytes written or a negative HN_TEXT_ERR_* code. */
int32_t hn_text_raster_glyph(int32_t font_id, int32_t glyph_id,
                             int32_t size_q8, uint8_t *out, int32_t out_cap);

/* Release host font handles (idempotent; called at host cleanup). */
void hn_text_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif /* HN_TEXT_H */
