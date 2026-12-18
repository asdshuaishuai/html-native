/*
 * hn_text_macos.c — macOS CoreText/CoreGraphics backend for hn:os/text (ABI
 * v0.3, engine/README.md). Plain C, no .m; linked against CoreText,
 * CoreFoundation and CoreGraphics.
 *
 * shape():
 *   - resolves the CSS-like family list to a base CTFont (system / Menlo /
 *     Times / concrete family names, quoted names accepted; bold = weight >= 600
 *     via CTFontCreateCopyWithSymbolicTraits, italic = symbolic italic trait);
 *   - builds a CTLine with the base font as kCTFontAttributeName; CoreText
 *     performs per-run font fallback (e.g. Helvetica -> PingFang SC for CJK);
 *   - enumerates CTRuns: glyph ids, actual run fonts (fallback included),
 *     positions and UTF-16 string indices (converted to UTF-8 byte clusters);
 *   - per-glyph advance_q8 is derived from consecutive CTLine glyph positions
 *     (so kerning and cross-run boundaries are exact), total_advance_q8 is the
 *     sum of the emitted advances; line ascent/descent/line_gap come from
 *     CTLineGetTypographicBounds (max over the fallback runs; base font for
 *     empty text);
 *   - x_offset/y_offset are the sub-q8 position residual (normally 0).
 *
 * raster_glyph():
 *   - CTFontGetBoundingRectsForGlyphs gives the outline box (y up, relative to
 *     the pen/baseline). Integer box: x0=floor(minx), x1=ceil(maxx),
 *     y0=floor(miny), y1=ceil(maxy); width=x1-x0, height=y1-y0;
 *     bearing_x=x0 (left edge relative to pen), bearing_y=y1 (top edge above
 *     baseline, positive up); descenders keep bearing_y < height;
 *   - draws the glyph with CTFontDrawGlyphs into an 8-bit alpha-only bitmap
 *     (row 0 = top row, matching the ABI: engine draws bitmap top at
 *     baseline - bearing_y). The CG context is bottom-left/y-up, so the glyph
 *     is placed at (-x0, -y0); no flip transform is applied to the glyph.
 *   - blank/outline-less glyphs (space etc.) return a 16-byte header with
 *     width=height=0.
 *
 * Known limits (M2): single-line LTR; BiDi/RTL/vertical/complex shaping and
 * color emoji are out of scope. Font handles are interned by postscript name
 * + size + symbolic traits and live until hn_text_shutdown(). No raster cache
 * here (the engine caches bitmaps by (font_id, glyph_id, size_q8)).
 */

#include "hn_text.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>

#include <math.h>
#include <stdlib.h>
#include <string.h>

/* ------------------------------------------------------------------------- */
/* small helpers                                                             */

static void put_i32(uint8_t *p, int32_t v) {
  uint32_t u = (uint32_t)v;
  p[0] = (uint8_t)(u & 0xFF);
  p[1] = (uint8_t)((u >> 8) & 0xFF);
  p[2] = (uint8_t)((u >> 16) & 0xFF);
  p[3] = (uint8_t)((u >> 24) & 0xFF);
}

/* q8 = pixels * 256, rounded down (engine/README.md). */
static int32_t q8_floor(double v) {
  double x = floor(v * 256.0);
  if (!(x > -2147483648.0 && x < 2147483647.0)) return 0;
  return (int32_t)x;
}

static int32_t q8_floor_nonneg(double v) { return q8_floor(v < 0.0 ? 0.0 : v); }

/* Strict UTF-8 validation (used for text and family list). */
static int utf8_valid(const uint8_t *s, size_t n) {
  size_t i = 0;
  while (i < n) {
    uint8_t c = s[i];
    if (c < 0x80) {
      i++;
      continue;
    }
    size_t extra;
    uint32_t cp;
    if ((c & 0xE0) == 0xC0) {
      extra = 1;
      cp = (uint32_t)(c & 0x1F);
      if (cp < 0x02) return 0;
    } else if ((c & 0xF0) == 0xE0) {
      extra = 2;
      cp = (uint32_t)(c & 0x0F);
    } else if ((c & 0xF8) == 0xF0) {
      extra = 3;
      cp = (uint32_t)(c & 0x07);
      if (cp > 0x04) return 0;
    } else {
      return 0;
    }
    if (i + extra >= n + 0 && i + extra > n - 1) return 0;
    for (size_t j = 1; j <= extra; j++) {
      uint8_t cc = s[i + j];
      if ((cc & 0xC0) != 0x80) return 0;
      cp = (cp << 6) | (uint32_t)(cc & 0x3F);
    }
    if (extra == 2 && cp < 0x800) return 0;
    if (extra == 3 && cp < 0x10000) return 0;
    if (cp >= 0xD800 && cp <= 0xDFFF) return 0;
    if (cp > 0x10FFFF) return 0;
    i += extra + 1;
  }
  return 1;
}

/* Map each UTF-16 code-unit index to its UTF-8 byte offset. The map has
 * utf16_len + 1 entries; the final entry is n. Caller frees. */
static int32_t *utf16_map(const uint8_t *s, size_t n, int32_t *u16_len) {
  int32_t *map = malloc((n + 2) * sizeof(int32_t));
  if (!map) return NULL;
  size_t i = 0;
  int32_t u = 0;
  while (i < n) {
    size_t off = i;
    uint8_t c = s[i];
    uint32_t cp;
    if (c < 0x80) {
      cp = c;
      i += 1;
    } else if ((c & 0xE0) == 0xC0) {
      cp = ((uint32_t)(c & 0x1F) << 6) | (uint32_t)(s[i + 1] & 0x3F);
      i += 2;
    } else if ((c & 0xF0) == 0xE0) {
      cp = ((uint32_t)(c & 0x0F) << 12) | ((uint32_t)(s[i + 1] & 0x3F) << 6) |
           (uint32_t)(s[i + 2] & 0x3F);
      i += 3;
    } else {
      cp = ((uint32_t)(c & 0x07) << 18) | ((uint32_t)(s[i + 1] & 0x3F) << 12) |
           ((uint32_t)(s[i + 2] & 0x3F) << 6) | (uint32_t)(s[i + 3] & 0x3F);
      i += 4;
    }
    map[u++] = (int32_t)off;
    if (cp > 0xFFFF) map[u++] = (int32_t)off;
  }
  map[u] = (int32_t)n;
  *u16_len = u;
  return map;
}

/* ------------------------------------------------------------------------- */
/* font handle table                                                         */

#define HN_FONT_KEY_MAX 192

typedef struct {
  int32_t id;
  char key[HN_FONT_KEY_MAX];
  CTFontRef font;
} hn_font_slot_t;

static hn_font_slot_t *g_fonts = NULL;
static int32_t g_font_count = 0;
static int32_t g_font_cap = 0;
static int32_t g_font_next_id = 1;

/* Intern a CTFont (postscript name + size + symbolic traits) and return its
 * stable font_id, or 0 on failure. Retains the font. */
static int32_t font_intern(CTFontRef font) {
  if (!font) return 0;
  CFStringRef ps = CTFontCopyPostScriptName(font);
  if (!ps) return 0;
  char psbuf[128];
  int ok = CFStringGetCString(ps, psbuf, sizeof(psbuf), kCFStringEncodingUTF8);
  CFRelease(ps);
  if (!ok || !psbuf[0]) return 0;
  int32_t size_q8 = (int32_t)llround(CTFontGetSize(font) * 256.0);
  uint32_t traits = (uint32_t)CTFontGetSymbolicTraits(font);
  char key[HN_FONT_KEY_MAX];
  int kn = snprintf(key, sizeof(key), "%s|%d|%u", psbuf, (int)size_q8,
                    (unsigned)traits);
  if (kn <= 0 || (size_t)kn >= sizeof(key)) return 0;
  for (int32_t i = 0; i < g_font_count; i++) {
    if (strcmp(g_fonts[i].key, key) == 0) return g_fonts[i].id;
  }
  if (g_font_count >= HN_TEXT_MAX_FONTS) return 0;
  if (g_font_count == g_font_cap) {
    int32_t ncap = g_font_cap ? g_font_cap * 2 : 16;
    if (ncap > HN_TEXT_MAX_FONTS) ncap = HN_TEXT_MAX_FONTS;
    hn_font_slot_t *nf = realloc(g_fonts, (size_t)ncap * sizeof(*nf));
    if (!nf) return 0;
    g_fonts = nf;
    g_font_cap = ncap;
  }
  hn_font_slot_t *slot = &g_fonts[g_font_count++];
  slot->id = g_font_next_id++;
  snprintf(slot->key, sizeof(slot->key), "%s", key);
  slot->font = (CTFontRef)CFRetain(font);
  return slot->id;
}

static CTFontRef font_by_id(int32_t id) {
  if (id <= 0) return NULL;
  for (int32_t i = 0; i < g_font_count; i++) {
    if (g_fonts[i].id == id) return g_fonts[i].font;
  }
  return NULL;
}

void hn_text_shutdown(void) {
  for (int32_t i = 0; i < g_font_count; i++) {
    if (g_fonts[i].font) CFRelease(g_fonts[i].font);
  }
  free(g_fonts);
  g_fonts = NULL;
  g_font_count = 0;
  g_font_cap = 0;
  g_font_next_id = 1;
}

/* ------------------------------------------------------------------------- */
/* family resolution                                                         */

static void normalize_name(const char *s, size_t n, char *out, size_t cap) {
  size_t o = 0;
  for (size_t i = 0; i < n && o + 1 < cap; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '-' ||
        c == '_' || c == '.')
      continue;
    if (c >= 'A' && c <= 'Z') c = (unsigned char)(c - 'A' + 'a');
    out[o++] = (char)c;
  }
  out[o] = '\0';
}

static int token_eq_ci(const char *tok, size_t len, const char *lit) {
  size_t ll = strlen(lit);
  if (len != ll) return 0;
  for (size_t i = 0; i < len; i++) {
    char a = tok[i], b = lit[i];
    if (a >= 'A' && a <= 'Z') a = (char)(a - 'A' + 'a');
    if (b >= 'A' && b <= 'Z') b = (char)(b - 'A' + 'a');
    if (a != b) return 0;
  }
  return 1;
}

/* Does the CTFont resolved from `tok` actually name that family/face? CoreText
 * silently falls back to Helvetica for unknown names, so verify by comparing
 * the normalized postscript/family name. */
static int font_matches_token(CTFontRef f, const char *tok, size_t tlen) {
  char want[128];
  normalize_name(tok, tlen, want, sizeof(want));
  if (!want[0]) return 0;
  char got[256];
  char norm[128];
  CFStringRef ps = CTFontCopyPostScriptName(f);
  if (ps) {
    int ok = CFStringGetCString(ps, got, sizeof(got), kCFStringEncodingUTF8);
    CFRelease(ps);
    if (ok) {
      normalize_name(got, strlen(got), norm, sizeof(norm));
      if (strcmp(norm, want) == 0) return 1;
    }
  }
  CFStringRef fam = CTFontCopyFamilyName(f);
  if (fam) {
    int ok = CFStringGetCString(fam, got, sizeof(got), kCFStringEncodingUTF8);
    CFRelease(fam);
    if (ok) {
      normalize_name(got, strlen(got), norm, sizeof(norm));
      if (strcmp(norm, want) == 0) return 1;
    }
  }
  return 0;
}

static CTFontRef create_named_font(const char *name, double size) {
  CFStringRef n = CFStringCreateWithCString(kCFAllocatorDefault, name,
                                            kCFStringEncodingUTF8);
  if (!n) return NULL;
  CTFontRef f = CTFontCreateWithName(n, (CGFloat)size, NULL);
  CFRelease(n);
  return f;
}

static CTFontRef create_system_font(double size) {
  /* C99 oracle (hnsoft FreeType) uses PingFang.ttc as its single face; use
   * PingFang SC as our default sans/system base so Latin+CJK metrics match
   * the oracle closely. Fall back to the system UI font if unavailable. */
  CTFontRef f = create_named_font("PingFang SC", size);
  if (!f)
    f = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, (CGFloat)size, NULL);
  if (!f) f = create_named_font("Helvetica", size);
  return f;
}

/* Trim spaces and matching surrounding quotes from [b, e). */
static void trim_token(const char *buf, size_t *b, size_t *e) {
  while (*b < *e && (buf[*b] == ' ' || buf[*b] == '\t' || buf[*b] == '\r' ||
                     buf[*b] == '\n'))
    (*b)++;
  while (*e > *b && (buf[*e - 1] == ' ' || buf[*e - 1] == '\t' ||
                     buf[*e - 1] == '\r' || buf[*e - 1] == '\n'))
    (*e)--;
  if (*e > *b &&
      ((buf[*b] == '"' && buf[*e - 1] == '"') ||
       (buf[*b] == '\'' && buf[*e - 1] == '\''))) {
    (*b)++;
    (*e)--;
    while (*b < *e && (buf[*b] == ' ' || buf[*b] == '\t')) (*b)++;
    while (*e > *b && (buf[*e - 1] == ' ' || buf[*e - 1] == '\t')) (*e)--;
  }
}

/* Create the base CTFont for a CSS-like family list. `family` is validated
 * UTF-8 without NUL and NUL-terminated by the caller's copy. Tries each
 * comma-separated token in order; generic keywords map to concrete faces
 * (monospace/ui-monospace -> Menlo, sans-serif/system-ui/system -> system UI
 * font, serif/ui-serif -> Times New Roman); unknown/missing families are
 * skipped; if nothing matches, falls back to the system UI font. Bold
 * (weight >= 600) and italic are applied with symbolic traits. */
static CTFontRef create_base_font(const uint8_t *family, int32_t family_len,
                                  double size, int32_t weight, int32_t italic) {
  CTFontRef base = NULL;
  if (family_len > 0 && family) {
    char *buf = malloc((size_t)family_len + 1);
    if (!buf) return NULL;
    memcpy(buf, family, (size_t)family_len);
    buf[family_len] = '\0';
    char *p = buf;
    while (*p) {
      char *comma = strchr(p, ',');
      if (comma) *comma = '\0';
      size_t b = 0, e = strlen(p);
      trim_token(p, &b, &e);
      if (e > b) {
        const char *tok = p + b;
        size_t tlen = e - b;
        if (token_eq_ci(tok, tlen, "monospace") ||
            token_eq_ci(tok, tlen, "ui-monospace")) {
          base = create_named_font("Menlo", size);
          if (!base) base = create_named_font("Monaco", size);
        } else if (token_eq_ci(tok, tlen, "sans-serif") ||
                   token_eq_ci(tok, tlen, "ui-sans-serif") ||
                   token_eq_ci(tok, tlen, "system-ui") ||
                   token_eq_ci(tok, tlen, "-apple-system") ||
                   token_eq_ci(tok, tlen, "system")) {
          base = create_system_font(size);
        } else if (token_eq_ci(tok, tlen, "serif") ||
                   token_eq_ci(tok, tlen, "ui-serif")) {
          base = create_named_font("Times New Roman", size);
          if (!base) base = create_named_font("Times", size);
        } else if (token_eq_ci(tok, tlen, "cursive") ||
                   token_eq_ci(tok, tlen, "fantasy")) {
          base = create_system_font(size);
        } else {
          CFStringRef name = CFStringCreateWithBytes(
              kCFAllocatorDefault, (const UInt8 *)tok, (CFIndex)tlen,
              kCFStringEncodingUTF8, false);
          if (name) {
            CTFontRef f = CTFontCreateWithName(name, (CGFloat)size, NULL);
            CFRelease(name);
            if (f && font_matches_token(f, tok, tlen)) {
              base = f;
            } else if (f) {
              CFRelease(f);
            }
          }
        }
        if (base) break;
      }
      if (!comma) break;
      p = comma + 1;
    }
    free(buf);
  }
  if (!base) base = create_system_font(size);
  if (!base) return NULL;

  CTFontSymbolicTraits want = 0;
  if (weight >= 600) want |= kCTFontBoldTrait;
  if (italic) want |= kCTFontItalicTrait;
  if (want) {
    CTFontRef styled =
        CTFontCreateCopyWithSymbolicTraits(base, (CGFloat)size, NULL, want, want);
    if (styled) {
      CFRelease(base);
      base = styled;
    } else {
      /* Some CJK faces have a bold face but no italic face (e.g. PingFang SC):
       * keep the bold half when italic cannot be applied. */
      CTFontSymbolicTraits half =
          (weight >= 600) ? kCTFontBoldTrait : (CTFontSymbolicTraits)0;
      if (half && italic) {
        CTFontRef b2 = CTFontCreateCopyWithSymbolicTraits(
            base, (CGFloat)size, NULL, half, half);
        if (b2) {
          CFRelease(base);
          base = b2;
        }
      }
    }
  }
  return base;
}

/* ------------------------------------------------------------------------- */
/* shape                                                                     */

typedef struct {
  uint32_t glyph_id;
  int32_t font_id;
  int32_t cluster;
  double x, y;
} raw_glyph_t;

static void write_shape_header(uint8_t *out, int32_t glyph_count,
                               int32_t ascent_q8, int32_t descent_q8,
                               int32_t line_gap_q8, int32_t total_advance_q8) {
  put_i32(out + 0, glyph_count);
  put_i32(out + 4, ascent_q8);
  put_i32(out + 8, descent_q8);
  put_i32(out + 12, line_gap_q8);
  put_i32(out + 16, total_advance_q8);
  put_i32(out + 20, 0); /* flags (reserved) */
  put_i32(out + 24, 0); /* reserved */
  put_i32(out + 28, 0); /* reserved */
}

/* Short ASCII fast path: per-char glyphs + advances from CoreText without
 * CTLine/attributed-string overhead (no kerning; ASCII short tokens like
 * numbers/labels). Falls back to full CTLine on any missing glyph. */
static int32_t fast_shape_ascii(CTFontRef base, const uint8_t *text, int32_t len,
                                uint8_t *out, int32_t out_cap) {
  int32_t need = HN_TEXT_SHAPE_HEADER + len * HN_TEXT_GLYPH_RECORD;
  if (out_cap < need) return HN_TEXT_ERR_BAD_ARG;
  int32_t fid = font_intern(base);
  if (fid <= 0) return -1;
  UniChar u[16];
  CGGlyph g[16];
  CGSize adv[16];
  for (int32_t i = 0; i < len; i++) u[i] = (UniChar)text[i];
  if (!CTFontGetGlyphsForCharacters(base, u, g, len)) return -1;
  CTFontGetAdvancesForGlyphs(base, kCTFontOrientationDefault, g, adv, len);
  int32_t asc = q8_floor_nonneg(CTFontGetAscent(base));
  int32_t desc = q8_floor_nonneg(CTFontGetDescent(base));
  int32_t gap = q8_floor_nonneg(CTFontGetLeading(base));
  int32_t total = 0;
  for (int32_t i = 0; i < len; i++) {
    int32_t a = (int32_t)llround((double)adv[i].width * 256.0);
    if (a < 0) a = 0;
    uint8_t *p = out + HN_TEXT_SHAPE_HEADER + i * HN_TEXT_GLYPH_RECORD;
    put_i32(p + 0, (int32_t)g[i]);
    put_i32(p + 4, fid);
    put_i32(p + 8, a);
    put_i32(p + 12, 0);
    put_i32(p + 16, 0);
    put_i32(p + 20, (int32_t)i);
    total += a;
  }
  write_shape_header(out, len, asc, desc, gap, total);
  return need;
}

int32_t hn_text_shape(const uint8_t *text, int32_t text_len,
                      const uint8_t *family, int32_t family_len,
                      int32_t size_q8, int32_t weight, int32_t italic,
                      uint8_t *out, int32_t out_cap) {
  if (!out || out_cap < HN_TEXT_SHAPE_HEADER) return HN_TEXT_ERR_BAD_ARG;
  if (text_len < 0 || family_len < 0 ||
      (uint32_t)text_len > HN_TEXT_MAX_TEXT_BYTES ||
      (uint32_t)family_len > HN_TEXT_MAX_FAMILY_BYTES)
    return HN_TEXT_ERR_BAD_ARG;
  if (text_len > 0 && !text) return HN_TEXT_ERR_BAD_ARG;
  if (family_len > 0 && !family) return HN_TEXT_ERR_BAD_ARG;
  if (size_q8 < HN_TEXT_MIN_SIZE_Q8 || size_q8 > HN_TEXT_MAX_SIZE_Q8)
    return HN_TEXT_ERR_BAD_ARG;
  if (weight < HN_TEXT_MIN_WEIGHT || weight > HN_TEXT_MAX_WEIGHT)
    return HN_TEXT_ERR_BAD_ARG;
  if (italic != 0 && italic != 1) return HN_TEXT_ERR_BAD_ARG;
  if (text_len > 0 && !utf8_valid(text, (size_t)text_len))
    return HN_TEXT_ERR_BAD_ARG;
  if (family_len > 0) {
    if (!utf8_valid(family, (size_t)family_len)) return HN_TEXT_ERR_BAD_ARG;
    if (memchr(family, '\0', (size_t)family_len)) return HN_TEXT_ERR_BAD_ARG;
  }

  double size = (double)size_q8 / 256.0;
  CTFontRef base =
      create_base_font(family, family_len, size, weight, italic);
  if (!base) return HN_TEXT_ERR_INTERNAL;

  if (text_len > 0 && text_len <= 12) {
    bool ascii = true;
    for (int32_t i = 0; i < text_len; i++) {
      if (text[i] < 0x20 || text[i] > 0x7E) {
        ascii = false;
        break;
      }
    }
    if (ascii) {
      int32_t frc = fast_shape_ascii(base, text, text_len, out, out_cap);
      if (frc >= 0) {
        CFRelease(base);
        return frc;
      }
    }
  }

  int32_t rc = HN_TEXT_ERR_INTERNAL;
  int32_t *u16map = NULL;
  int32_t u16_len = 0;
  CFStringRef str = NULL;
  CFDictionaryRef attrs = NULL;
  CFAttributedStringRef as = NULL;
  CTLineRef line = NULL;
  raw_glyph_t *raw = NULL;

  /* Empty text: header only, metrics from the base font, zero advance. */
  if (text_len == 0) {
    int32_t asc = q8_floor_nonneg(CTFontGetAscent(base));
    int32_t desc = q8_floor_nonneg(CTFontGetDescent(base));
    int32_t gap = q8_floor_nonneg(CTFontGetLeading(base));
    write_shape_header(out, 0, asc, desc, gap, 0);
    rc = HN_TEXT_SHAPE_HEADER;
    goto done;
  }

  u16map = utf16_map(text, (size_t)text_len, &u16_len);
  if (!u16map) goto done;

  str = CFStringCreateWithBytes(kCFAllocatorDefault, text, (CFIndex)text_len,
                                kCFStringEncodingUTF8, false);
  if (!str) {
    rc = HN_TEXT_ERR_BAD_ARG;
    goto done;
  }
  const void *akeys[] = {kCTFontAttributeName};
  const void *avals[] = {base};
  attrs = CFDictionaryCreate(kCFAllocatorDefault, akeys, avals, 1,
                             &kCFTypeDictionaryKeyCallBacks,
                             &kCFTypeDictionaryValueCallBacks);
  if (!attrs) goto done;
  as = CFAttributedStringCreate(kCFAllocatorDefault, str, attrs);
  if (!as) goto done;
  line = CTLineCreateWithAttributedString(as);
  if (!line) goto done;

  double line_asc = 0.0, line_desc = 0.0, line_lead = 0.0;
  double line_width =
      CTLineGetTypographicBounds(line, &line_asc, &line_desc, &line_lead);
  if (!isfinite(line_width) || line_width < 0.0) line_width = 0.0;

  CFArrayRef runs = CTLineGetGlyphRuns(line);
  CFIndex nruns = runs ? CFArrayGetCount(runs) : 0;

  /* Pass 1: count glyphs so we can validate out_cap before writing. */
  size_t total = 0;
  for (CFIndex r = 0; r < nruns; r++) {
    CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, r);
    CFIndex n = CTRunGetGlyphCount(run);
    if (n > 0) total += (size_t)n;
  }
  if (total > (size_t)((INT32_MAX - HN_TEXT_SHAPE_HEADER) / HN_TEXT_GLYPH_RECORD))
    goto done;
  int64_t need = (int64_t)HN_TEXT_SHAPE_HEADER +
                 (int64_t)total * HN_TEXT_GLYPH_RECORD;
  if (need > out_cap) {
    rc = HN_TEXT_ERR_BAD_ARG;
    goto done;
  }

  if (total > 0) {
    raw = malloc(total * sizeof(*raw));
    if (!raw) goto done;
  }
  size_t gi = 0;
  for (CFIndex r = 0; r < nruns; r++) {
    CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, r);
    CFIndex n = CTRunGetGlyphCount(run);
    if (n <= 0) continue;
    CFDictionaryRef rattr = CTRunGetAttributes(run);
    CTFontRef rfont = rattr
                          ? (CTFontRef)CFDictionaryGetValue(rattr,
                                                           kCTFontAttributeName)
                          : NULL;
    if (!rfont) rfont = base;
    int32_t fid = font_intern(rfont);
    if (fid == 0) goto done;
    CGGlyph *gids = malloc((size_t)n * sizeof(*gids));
    CGPoint *poss = malloc((size_t)n * sizeof(*poss));
    CFIndex *sidx = malloc((size_t)n * sizeof(*sidx));
    if (!gids || !poss || !sidx) {
      free(gids);
      free(poss);
      free(sidx);
      goto done;
    }
    CTRunGetGlyphs(run, CFRangeMake(0, 0), gids);
    CTRunGetPositions(run, CFRangeMake(0, 0), poss);
    CTRunGetStringIndices(run, CFRangeMake(0, 0), sidx);
    if (gi + (size_t)n > total) {
      free(gids);
      free(poss);
      free(sidx);
      goto done;
    }
    for (CFIndex i = 0; i < n; i++) {
      CFIndex si = sidx[i];
      int32_t cluster = 0;
      if (si >= 0 && si <= (CFIndex)u16_len) cluster = u16map[si];
      raw[gi].glyph_id = (uint32_t)gids[i];
      raw[gi].font_id = fid;
      raw[gi].cluster = cluster;
      raw[gi].x = (double)poss[i].x;
      raw[gi].y = (double)poss[i].y;
      gi++;
    }
    free(gids);
    free(poss);
    free(sidx);
  }
  if (gi != total) goto done;

  if (total == 0) {
    /* Degenerate: line produced no glyphs (e.g. only control characters). */
    write_shape_header(out, 0, q8_floor_nonneg(line_asc),
                       q8_floor_nonneg(line_desc), q8_floor_nonneg(line_lead),
                       0);
    rc = HN_TEXT_SHAPE_HEADER;
    goto done;
  }

  /* Pass 2: pen positions in q8. Advance = next position boundary - current;
   * the final boundary is the CTLine typographic width (includes trailing
   * whitespace, matching the sum of CTRun advances). This keeps kerning and
   * run-boundary spacing exact and makes sum(advance_q8) == total_advance_q8. */
  int32_t start_q8 = q8_floor(raw[0].x);
  int32_t pen_q8 = start_q8;
  for (size_t i = 0; i < total; i++) {
    double next_x = (i + 1 < total) ? raw[i + 1].x : line_width;
    int32_t next_q8 = q8_floor(next_x);
    int32_t pos_q8 = q8_floor(raw[i].x);
    int32_t adv = next_q8 - pen_q8;
    int32_t xoff = pos_q8 - pen_q8;
    int32_t yoff = q8_floor(raw[i].y);
    uint8_t *p = out + HN_TEXT_SHAPE_HEADER + i * HN_TEXT_GLYPH_RECORD;
    put_i32(p + 0, (int32_t)raw[i].glyph_id);
    put_i32(p + 4, raw[i].font_id);
    put_i32(p + 8, adv);
    put_i32(p + 12, xoff);
    put_i32(p + 16, yoff);
    put_i32(p + 20, raw[i].cluster);
    pen_q8 = next_q8;
  }
  int32_t total_adv = pen_q8 - start_q8;
  write_shape_header(out, (int32_t)total, q8_floor_nonneg(line_asc),
                     q8_floor_nonneg(line_desc), q8_floor_nonneg(line_lead),
                     total_adv);
  rc = (int32_t)need;

done:
  free(raw);
  if (line) CFRelease(line);
  if (as) CFRelease(as);
  if (attrs) CFRelease(attrs);
  if (str) CFRelease(str);
  free(u16map);
  CFRelease(base);
  return rc;
}

/* ------------------------------------------------------------------------- */
/* raster_glyph                                                              */

int32_t hn_text_raster_glyph(int32_t font_id, int32_t glyph_id,
                             int32_t size_q8, uint8_t *out, int32_t out_cap) {
  if (!out || out_cap < HN_TEXT_RASTER_HEADER) return HN_TEXT_ERR_BAD_ARG;
  if (glyph_id < 0 || glyph_id > 0xFFFF) return HN_TEXT_ERR_BAD_ARG;
  if (size_q8 < HN_TEXT_MIN_SIZE_Q8 || size_q8 > HN_TEXT_MAX_SIZE_Q8)
    return HN_TEXT_ERR_BAD_ARG;
  CTFontRef slot = font_by_id(font_id);
  if (!slot) return HN_TEXT_ERR_BAD_ARG;

  double size = (double)size_q8 / 256.0;
  CTFontRef font = slot;
  int scaled = 0;
  if ((int32_t)llround(CTFontGetSize(slot) * 256.0) != size_q8) {
    font = CTFontCreateCopyWithAttributes(slot, (CGFloat)size, NULL, NULL);
    if (!font) return HN_TEXT_ERR_INTERNAL;
    scaled = 1;
  }

  CGGlyph g = (CGGlyph)glyph_id;
  CGRect bbox = CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationDefault,
                                                &g, NULL, 1);
  double minx = (double)bbox.origin.x;
  double miny = (double)bbox.origin.y;
  double maxx = minx + (double)bbox.size.width;
  double maxy = miny + (double)bbox.size.height;

  int32_t rc;
  int blank = !isfinite(minx) || !isfinite(miny) || !isfinite(maxx) ||
              !isfinite(maxy) || !(maxx > minx) || !(maxy > miny);
  int x0 = 0, y0 = 0, x1 = 0, y1 = 0, w = 0, h = 0;
  if (!blank) {
    x0 = (int)floor(minx);
    x1 = (int)ceil(maxx);
    y0 = (int)floor(miny);
    y1 = (int)ceil(maxy);
    w = x1 - x0;
    h = y1 - y0;
    if (w <= 0 || h <= 0) blank = 1;
  }
  if (blank) {
    put_i32(out + 0, 0);
    put_i32(out + 4, 0);
    put_i32(out + 8, 0);
    put_i32(out + 12, 0);
    rc = HN_TEXT_RASTER_HEADER;
    goto done;
  }
  if (w > HN_TEXT_MAX_GLYPH_DIM || h > HN_TEXT_MAX_GLYPH_DIM ||
      (uint64_t)w * (uint64_t)h > HN_TEXT_MAX_GLYPH_PIXELS) {
    rc = HN_TEXT_ERR_INTERNAL;
    goto done;
  }
  int64_t need = (int64_t)HN_TEXT_RASTER_HEADER + (int64_t)w * h;
  if (need > out_cap) {
    rc = HN_TEXT_ERR_BAD_ARG;
    goto done;
  }

  uint8_t *alpha = malloc((size_t)w * (size_t)h);
  if (!alpha) {
    rc = HN_TEXT_ERR_INTERNAL;
    goto done;
  }
  memset(alpha, 0, (size_t)w * (size_t)h);
  CGContextRef ctx =
      CGBitmapContextCreate(alpha, (size_t)w, (size_t)h, 8, (size_t)w, NULL,
                            kCGImageAlphaOnly);
  if (!ctx) {
    free(alpha);
    rc = HN_TEXT_ERR_INTERNAL;
    goto done;
  }
  CGContextSetShouldAntialias(ctx, true);
  CGContextSetAllowsAntialiasing(ctx, true);
  CGContextSetShouldSmoothFonts(ctx, false);
  CGContextSetAllowsFontSmoothing(ctx, false);
  CGContextSetTextDrawingMode(ctx, kCGTextFill);
  CGContextSetGrayFillColor(ctx, 1.0, 1.0);
  /* CG user space is y-up and row 0 is the top row. Glyph font coords map to
   * bitmap user space by (fx - x0, fy - y0): the pen origin lands at
   * (-x0, -y0), so the outline top y1 maps to user y = h (bitmap row 0). */
  CGPoint pos = {(CGFloat)(-x0), (CGFloat)(-y0)};
  CTFontDrawGlyphs(font, &g, &pos, 1, ctx);
  CGContextRelease(ctx);

  put_i32(out + 0, w);
  put_i32(out + 4, h);
  put_i32(out + 8, x0); /* bearing_x: pen -> bitmap left */
  put_i32(out + 12, y1); /* bearing_y: baseline -> bitmap top (up positive) */
  memcpy(out + HN_TEXT_RASTER_HEADER, alpha, (size_t)w * (size_t)h);
  free(alpha);
  rc = (int32_t)need;

done:
  if (scaled) CFRelease(font);
  return rc;
}

int hn_text_available(void) { return 1; }
