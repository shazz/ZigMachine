/* ZM-X v3's bench (tests/test_zmx3_bench.py): the true-colour loops each v3 op was chosen for, at
 * 320x200 RGB565 (two pixels a 32-bit word), on the core in Verilator (dcache_tb, read wait 32).
 *
 *   blur   one radial-blur pass toward the centre (a zoom blur): each pixel averaged with the
 *          pixel 15/16 of the way from the centre to it (a zoomed fetch: two u16 loads packed
 *          into a word, Q8 steps). Plain: the 565 floor-average SWAR, (a & b) + (((a ^ b) &
 *          0xF7DEF7DE) >> 1), 5 ops a word; v3: avg565.
 *   glow   an additive glow: picture + glow buffer, saturating per channel. Plain: the best
 *          SWAR I know (top bits split off, carries found, a per-channel mask built), 14 ops;
 *          v3: add565s.
 *   fade   the picture scaled by s = 170 ((x * (s + 1)) >> 8 a channel). Plain: three channel
 *          fields with room for the product, three multiplies a word; v3: scale565.
 * Built twice: plain rv32im, and -DZMX3 (a Zmx23 core only). REPORT per kernel: id, cycles of
 * the warm second pass, an FNV-1a hash of the result (both builds must agree). */
#include <stdint.h>

#define DEV ((volatile uint32_t*)0xf0000000u)
#define W 320u
#define H 200u
#define N (W * H)
#define FB ((uint32_t*)0x40300000u)   /* the true-colour plane, 128,000 bytes */
#define SRC ((uint32_t*)0x40200140u)  /* the picture, offset off the way size from FB */
#define GLOW ((uint32_t*)0x40240280u) /* the glow buffer */
#define ZOOM 240u                     /* 15/16 in Q8 */
#define FADE 170u

volatile uint32_t zmx_traps; /* start.S counts traps here (none expected) */

#define OP(f7, a, b) ({ uint32_t r_; __asm__(".insn r CUSTOM_0, 0, %3, %0, %1, %2" : "=r"(r_) : "r"(a), "r"(b), "i"(f7)); r_; })

static inline uint32_t avg(uint32_t a, uint32_t b) {
#ifdef ZMX3
    return OP(14, a, b);
#else
    return (a & b) + (((a ^ b) & 0xF7DEF7DEu) >> 1);
#endif
}

static void blur(void) {
    const uint16_t* s16 = (const uint16_t*)SRC;
    for (uint32_t y = 0; y < H; y++) {
        int32_t sy = (int32_t)(H / 2) + (((int32_t)y - (int32_t)(H / 2)) * (int32_t)ZOOM >> 8);
        const uint16_t* zrow = s16 + (uint32_t)sy * W;
        const uint32_t* cur = SRC + y * (W / 2);
        uint32_t* out = FB + y * (W / 2);
        int32_t sx = (int32_t)(W / 2) * 256 - (int32_t)(W / 2) * (int32_t)ZOOM; /* Q8 of x = 0's sample */
        for (uint32_t i = 0; i < W / 2; i++) {
            uint32_t z = zrow[sx >> 8] | (uint32_t)zrow[(sx + (int32_t)ZOOM) >> 8] << 16;
            sx += 2 * (int32_t)ZOOM;
            out[i] = avg(cur[i], z);
        }
    }
}

static void glow(void) {
    for (uint32_t i = 0; i < N / 2u; i++) {
        uint32_t a = SRC[i], b = GLOW[i];
#ifdef ZMX3
        FB[i] = OP(12, a, b);
#else
        const uint32_t hi = 0x84108410u; /* each channel's top bit */
        uint32_t s = (a & ~hi) + (b & ~hi), x = a ^ b;
        uint32_t ov = ((a & b) | (x & s)) & hi; /* a channel's carry out */
        uint32_t lsb = ((ov & 0x80108010u) >> 4) | ((ov & 0x04000400u) >> 5);
        FB[i] = (s ^ (x & hi)) | (ov - lsb) | ov;
#endif
    }
}

static void fade(void) {
    for (uint32_t i = 0; i < N / 2u; i++) {
        uint32_t w = SRC[i];
#ifdef ZMX3
        FB[i] = OP(15, w, FADE);
#else
        const uint32_t k = FADE + 1u, f5 = 0x001F001Fu, f6 = 0x003F003Fu;
        uint32_t b = (((w & f5) * k) >> 8) & f5;
        uint32_t g = ((((w >> 5) & f6) * k) >> 8) & f6;
        uint32_t r = ((((w >> 11) & f5) * k) >> 8) & f5;
        FB[i] = b | g << 5 | r << 11;
#endif
    }
}

static uint32_t rng = 0x2545f491u;
static uint32_t next(void) {
    rng ^= rng << 13, rng ^= rng >> 17, rng ^= rng << 5;
    return rng;
}

static void fill(void) { /* a random picture; a glow that is dark (~70 % zero) with bright spots */
    for (uint32_t i = 0; i < N / 2u; i++) {
        uint32_t r = next();
        SRC[i] = r;
        GLOW[i] = (r >> 3) % 10u < 7u ? 0 : next();
    }
}

static void measure(uint32_t id, void (*k)(void)) {
    k();
    uint32_t c0 = DEV[1];
    k();
    uint32_t c1 = DEV[1], h = 2166136261u;
    for (uint32_t i = 0; i < N / 2u; i++) h = (h ^ FB[i]) * 16777619u;
    DEV[2] = id;
    DEV[2] = c1 - c0;
    DEV[2] = h;
}

int main(void) {
    fill();
    measure(1, blur);
    measure(2, glow);
    measure(3, fade);
    return 0;
}
