/* vsynth's blend scenario (HW 1.22.0, machine/video_blend.zig): every blend mode on every kind of plane
 * span, over a BACKGROUND that is not black (so a mode applied outside its plane's span shows), four frames:
 *   plane 0 TRUECOLOR_FULL (the whole raster), key on: a quarter of its pixels are TC_KEY; mode f % 4;
 *   plane 1 normal 8-bit (the window), palettes of every alpha; its handler sets its mode per line
 *            ((line + f) % 4) and toggles its key bit (an 8-bit plane ignores it);
 *   plane 2 a full 8-bit plane: odd frames medium overscan (stride 800), even ones stride-400 normal (the
 *            back-compat fullscreen); mode (f + 1) % 4;
 *   plane 3 TRUECOLOR (the window), an odd FB_BASE, key on; its handler moves TC_KEY every 16 lines
 *            between two values that both occur in its buffer; mode (f + 2) % 4.
 * The machine records each plane's line (hwMixLine) next to the frame; vmix composes with it. */
#include "vsynth.h"
#include "zm_memmap.h"

#define VRAM(k) (ZM_OFF_VRAM + (uint32_t)(k) * 0x40000u)
#define KEY_A 0xF81Fu /* magenta */
#define KEY_B 0x07E0u /* green */

static const uint32_t k_base[4] = {VRAM(0), VRAM(1), VRAM(2), VRAM(3) + 1};

static void set_mode(int p, uint32_t nibble) {
    uint32_t w = vs_r16(ZM_REG_BLEND);
    vs_w16(ZM_REG_BLEND, (w & ~(0xFu << (4 * p))) | (nibble & 0xFu) << (4 * p));
}

/* A 565 buffer: random pixels, a quarter of them `key`, some the other key. */
static void tc_fill(uint32_t base, uint32_t n, uint32_t key, uint32_t other) {
    for (uint32_t i = 0; i < n; i++) {
        uint32_t r = vs_rnd(), px = r % 4 == 0 ? key : r % 16 == 1 ? other : r >> 16;
        vs_w16(base + 2 * i, px);
    }
}

/* Every alpha, any colour: the 8-bit planes' palettes. */
static void alpha_palette(int p) {
    for (uint32_t i = 0; i < ZM_PAL_ENTRIES; i++)
        vs_w32(ZM_OFF_PAL + (uint32_t)p * ZM_PAL_BYTES + i * 4, (vs_rnd() & 0xFFFFFFu) | i << 24);
}

void vs_blend_setup(void) {
    vs_fill(ZM_OFF_VRAM, ZM_VRAM_BYTES);
    tc_fill(k_base[0], 400u * 280u, KEY_A, KEY_B);
    tc_fill(k_base[3] - 1, 320u * 200u, KEY_A, KEY_B);
    for (int p = 1; p < 3; p++) alpha_palette(p);
    vs_plane(0, ZM_FB_MODE_TRUECOLOR_FULL, ZM_TRUECOLOR_FULL_STRIDE, k_base[0], 0);
    vs_plane(1, ZM_FB_MODE_NORMAL, 320, k_base[1], 0);
    vs_plane(3, ZM_FB_MODE_TRUECOLOR, ZM_TRUECOLOR_STRIDE, k_base[3], 0);
    vs_w16(ZM_REG_FB_HBL_ID, 0); /* plane 0: no handler */
    vs_w16(ZM_REG_FB_HBL_ID + 4, 0); /* plane 2: none */
    vs_w32(ZM_REG_BACKGROUND, 0xFF4080C0u);
    vs_w16(ZM_REG_TC_KEY, KEY_A);
}

void vs_blend_frame(int f) {
    for (int p = 0; p < ZM_NB_PLANES; p++) vs_w32(ZM_REG_FB_BASE + (uint32_t)p * 4, k_base[p]);
    if (f & 1) vs_plane(2, ZM_FB_MODE_MEDIUM, ZM_RASTER_WIDTH, k_base[2], 0);
    else vs_plane(2, ZM_FB_MODE_NORMAL, ZM_STRIDE_FULLSCREEN, k_base[2], 0);
    vs_w16(ZM_REG_FB_HBL_ID + 4, 0);
    vs_w8(ZM_REG_RESOLUTION, f & 1 ? ZM_RES_MEDIUM : ZM_RES_PLANES);
    set_mode(0, (uint32_t)f % 4 | ZM_BLEND_KEY);
    set_mode(2, (uint32_t)(f + 1) % 4);
    set_mode(3, (uint32_t)(f + 2) % 4 | ZM_BLEND_KEY);
    vs_w16(ZM_REG_TC_KEY, KEY_A);
}

void vs_blend_hbl(uint32_t id, uint32_t plane, uint32_t line) {
    (void)id;
    if (plane == 1) set_mode(1, (line + vs_r16(ZM_REG_FRAME)) % 4 | (vs_rnd() & ZM_BLEND_KEY));
    if (plane == 3 && line % 16 == 0) vs_w16(ZM_REG_TC_KEY, line % 32 ? KEY_B : KEY_A);
}
