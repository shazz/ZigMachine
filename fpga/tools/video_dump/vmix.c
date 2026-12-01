/* vmix: the picture a browser shows for a recorded frame, computed from the
 * frame's PFBs exactly as site/js/sealed-loader.js and Chrome build it. It is the
 * oracle of the RTL plane mixer (rtl/video/zm_video_mix.v).
 *
 *   vmix frame <dir> <frame> [--layers] -> <dir>/f<frame>.mix     (800x280 RGB)
 *                                          <dir>/f<frame>.layers  (the 4 canvases, RGBA, if asked)
 *   vmix layers <layers.rgba> <mask> <out.rgb>   compose arbitrary canvases
 *   vmix --tube RRGGBB ...                       over another tube (both machines' is black)
 *
 * What the loader does: canvas i (stacked in DOM order, 0 at the bottom) gets
 * the PFB as it is after hwRenderPlane(i), for each enabled plane i; when no
 * plane is enabled, canvas 0 gets the PFB after hwClear. Canvases of disabled
 * planes are blank. The tube behind them is black (site/css/crt.css .container).
 *
 * What Chrome does (measured by tools/mix_chrome.mjs, exact on every one of
 * 65,536 colour x alpha pairs and on random 4-canvas stacks): putImageData
 * premultiplies, P = round(c * a / 255); each canvas is then drawn source-over,
 * D = P + (D * (256 - a) >> 8). That is Skia's software path; a GPU compositor
 * rounds differently (up to 4 levels on partial alpha).
 *
 * Blend modes (HW 1.22.0, machine/video_blend.zig): a frame recorded with f<N>.blend (each plane's line
 * records: mode [1:0], drawn [2], full [3]) mixes a plane's layer by its line's mode over its span (the
 * row if full, else the window's columns), source-over elsewhere; the browser then shows the machine's
 * own picture (hwMixPtr), which this rebuilds independently: ADD min(255, D + P), SUB max(0, D - P),
 * MUL D (256 - a + P) >> 8. Without the file every line is ALPHA, the stacked canvases above. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "zm_memmap.h"

#define W ZM_RASTER_WIDTH
#define H ZM_RASTER_HEIGHT
#define PX (W * H)
#define CANVASES ZM_NB_PLANES

static uint8_t k_tube[3] = {0x00, 0x00, 0x00};

static unsigned div255(unsigned x) { return (x + 128 + ((x + 128) >> 8)) >> 8; }

static uint8_t g_blend[CANVASES][H]; /* f<N>.blend, or zero: every line ALPHA */

/* The mode canvas k's pixel i is mixed by (machine/video_blend.zig mixRow). */
static unsigned mode_at(int k, int i) {
    unsigned l = g_blend[k][i / W], x = (unsigned)(i % W);
    unsigned in = (l & 8) || (x >= ZM_RASTER_BORDER_X && x < ZM_RASTER_BORDER_X + ZM_RASTER_VIS_WIDTH);
    return (l & 4) && in ? l & 3 : 0;
}

static unsigned mix(unsigned mode, unsigned c, unsigned a, unsigned d) {
    unsigned p = div255(c * a);
    switch (mode) {
    case 1: return d + p > 255 ? 255 : d + p;
    case 2: return d > p ? d - p : 0;
    case 3: return (d * (256u - a + p)) >> 8;
    default: return p + ((d * (256u - a)) >> 8);
    }
}

/* Every canvas in `mask`, bottom first, over the tube: RGBA in, RGB out. */
static int compose(const uint8_t* canvases, unsigned mask, uint8_t* out) {
    for (int i = 0; i < PX; i++) {
        unsigned d[3] = {k_tube[0], k_tube[1], k_tube[2]};
        for (int k = 0; k < CANVASES; k++) {
            if (!((mask >> k) & 1)) continue;
            const uint8_t* s = canvases + ((size_t)k * PX + (size_t)i) * 4;
            unsigned mode = mode_at(k, i);
            for (int c = 0; c < 3; c++) d[c] = mix(mode, s[c], s[3], d[c]);
        }
        for (int c = 0; c < 3; c++) {
            if (d[c] > 255) return -1; /* cannot happen; a model error if it does */
            out[(size_t)i * 3 + c] = (uint8_t)d[c];
        }
    }
    return 0;
}

static uint8_t* slurp(const char* path, size_t want) {
    FILE* f = fopen(path, "rb");
    uint8_t* b = malloc(want + 1);
    size_t got = f ? fread(b, 1, want + 1, f) : 0;
    if (f) fclose(f);
    if (got != want) {
        fprintf(stderr, "vmix: %s: want %zu bytes, got %zu\n", path, want, got);
        exit(1);
    }
    return b;
}

static void spit(const char* path, const uint8_t* b, size_t n) {
    FILE* f = fopen(path, "wb");
    if (!f || fwrite(b, 1, n, f) != n) {
        fprintf(stderr, "vmix: cannot write %s\n", path);
        exit(1);
    }
    fclose(f);
}

/* The canvases the loader fills for one recorded frame, and which are drawn. */
static unsigned frame_canvases(const char* dir, const char* frame, uint8_t* canvases) {
    char path[1024];
    unsigned planes = 0;
    int vram = 0;
    snprintf(path, sizeof path, "%s/f%s.meta", dir, frame);
    FILE* m = fopen(path, "r");
    if (!m || fscanf(m, "planes %u vram_changed %d", &planes, &vram) != 2) {
        fprintf(stderr, "vmix: cannot read %s\n", path);
        exit(1);
    }
    fclose(m);
    int n = 1 + __builtin_popcount(planes);
    snprintf(path, sizeof path, "%s/f%s.pfb", dir, frame);
    uint8_t* pfb = slurp(path, (size_t)n * PX * 4);
    memset(canvases, 0, (size_t)CANVASES * PX * 4);
    if (!planes) memcpy(canvases, pfb, (size_t)PX * 4); /* no plane: the cleared PFB */
    for (int p = 0, at = 1; p < CANVASES; p++)
        if ((planes >> p) & 1) memcpy(canvases + (size_t)p * PX * 4, pfb + (size_t)at++ * PX * 4, (size_t)PX * 4);
    free(pfb);
    snprintf(path, sizeof path, "%s/f%s.blend", dir, frame);
    FILE* b = fopen(path, "rb");
    memset(g_blend, 0, sizeof g_blend);
    if (b && fread(g_blend, 1, sizeof g_blend, b) != sizeof g_blend) {
        fprintf(stderr, "vmix: %s: short\n", path);
        exit(1);
    }
    if (b) fclose(b);
    return planes ? planes : 1u;
}

int main(int argc, char** argv) {
    static uint8_t canvases[(size_t)CANVASES * PX * 4], out[(size_t)PX * 3];
    char path[1024];
    unsigned mask;
    if (argc > 2 && !strcmp(argv[1], "--tube")) {
        char* end;
        unsigned long rgb = strtoul(argv[2], &end, 16);
        if (*end || end - argv[2] != 6) {
            fprintf(stderr, "vmix: --tube wants RRGGBB in hex, not %s\n", argv[2]);
            return 2;
        }
        for (int c = 0; c < 3; c++) k_tube[c] = (uint8_t)(rgb >> (16 - 8 * c));
        argc -= 2, argv += 2;
    }
    if ((argc == 4 || (argc == 5 && !strcmp(argv[4], "--layers"))) && !strcmp(argv[1], "frame")) {
        mask = frame_canvases(argv[2], argv[3], canvases);
        snprintf(path, sizeof path, "%s/f%s.layers", argv[2], argv[3]);
        if (argc == 5) spit(path, canvases, sizeof canvases);
        snprintf(path, sizeof path, "%s/f%s.mix", argv[2], argv[3]);
    } else if (argc == 5 && !strcmp(argv[1], "layers")) {
        uint8_t* b = slurp(argv[2], sizeof canvases);
        memcpy(canvases, b, sizeof canvases);
        free(b);
        mask = (unsigned)strtoul(argv[3], NULL, 0);
        snprintf(path, sizeof path, "%s", argv[4]);
    } else {
        fprintf(stderr, "usage: vmix [--tube RRGGBB] frame <dir> <frame> [--layers]\n"
                        "       vmix [--tube RRGGBB] layers <layers.rgba> <mask> <out.rgb>\n");
        return 2;
    }
    if (compose(canvases, mask, out)) {
        fprintf(stderr, "vmix: a channel overflowed 255\n");
        return 1;
    }
    spit(path, out, sizeof out);
    return 0;
}
