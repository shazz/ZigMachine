/* ZM-X v2's bench (tests/test_zmx2_bench.py): the cart loops each v2 op was chosen for, at full
 * frame, on the core in Verilator (dcache_tb, read wait 32 = a ~48-cycle line miss).
 *
 *   darken  racer's car shadow (apps/zig/scenes/racer/shadow.zig darkenW, M5 path): every
 *           pixel one step down its 8-entry palette ramp, ramp bottoms and indices < 16 kept.
 *           Plain: that file's SWAR (4 px a word, ~10 ops); v2: max8u(max8u(sub8s(w, 1),
 *           w & 0xF8..), min8u(w, 0x0F..)), 5 ops.
 *   key     a 320x200 sprite over the plane, colour 0 transparent (replicants.zig:308,
 *           scrolllab/filters.zig, union/world_cells.zig: `if (p != 0) dst = p`). Plain: that
 *           loop a byte at a time; v2: key8, 4 px a word.
 *   bswap   big-endian words to native (naos_nitrowave/st.zig, swedish_newyear/st.zig:
 *           @byteSwap, no Zbb on ZIGGY). Plain: the shifts and masks GCC emits; v2: perm8.
 * Built twice: plain rv32im, and -DZMX2 (the v2 core only). REPORT per kernel: id, cycles of
 * the warm second pass, an FNV-1a hash of the result (both builds must agree). */
#include <stdint.h>

#define DEV ((volatile uint32_t*)0xf0000000u)
#define FB ((uint8_t*)0x40300000u)  /* 320 x 200, the plane */
#define SPR ((uint8_t*)0x40280140u) /* 320 x 200, the sprite: not a multiple of the way size from FB */
#define N (320u * 200u)

volatile uint32_t zmx_traps; /* start.S counts traps here (none expected) */

#define OP(f7, a, b) ({ uint32_t r_; __asm__(".insn r CUSTOM_0, 0, %3, %0, %1, %2" : "=r"(r_) : "r"(a), "r"(b), "i"(f7)); r_; })
#define SUB8S(a, b) OP(4, a, b)

static void darken(void) {
    uint32_t* p = (uint32_t*)FB;
    for (uint32_t i = 0; i < N / 4u; i++) {
        uint32_t w = p[i];
#ifdef ZMX2
        p[i] = OP(9, OP(9, SUB8S(w, 0x01010101u), w & 0xF8F8F8F8u), OP(8, w, 0x0F0F0F0Fu));
#else
        uint32_t level = ((w & 0x07070707u) + 0x7F7F7F7Fu) & 0x80808080u;
        uint32_t ramp = (((w >> 4) & 0x0F0F0F0Fu) + 0x7F7F7F7Fu) & 0x80808080u;
        p[i] = w - ((level & ramp) >> 7);
#endif
    }
}

static void key(void) {
#ifdef ZMX2
    uint32_t *d = (uint32_t*)FB, *s = (uint32_t*)SPR;
    for (uint32_t i = 0; i < N / 4u; i++) d[i] = OP(10, s[i], d[i]);
#else
    for (uint32_t i = 0; i < N; i++) {
        uint8_t c = SPR[i];
        if (c != 0) FB[i] = c;
    }
#endif
}

static void bswap(void) {
    uint32_t *d = (uint32_t*)FB, *s = (uint32_t*)SPR;
    for (uint32_t i = 0; i < N / 4u; i++) {
        uint32_t w = s[i];
#ifdef ZMX2
        d[i] = OP(11, w, 0x00010203u);
#else
        d[i] = (w >> 24) | ((w >> 8) & 0xFF00u) | ((w << 8) & 0xFF0000u) | (w << 24);
#endif
    }
}

static uint32_t rng = 0x2545f491u;
static uint32_t next(void) {
    rng ^= rng << 13, rng ^= rng >> 17, rng ^= rng << 5;
    return rng;
}

static void fill(void) { /* a plane of ramp indices, a sprite that is ~60 % transparent */
    for (uint32_t i = 0; i < N; i++) {
        uint32_t r = next();
        FB[i] = (uint8_t)r;
        SPR[i] = (r >> 8) % 5u < 3u ? 0 : (uint8_t)(r >> 16);
    }
}

static void measure(uint32_t id, void (*k)(void)) {
    k();
    uint32_t c0 = DEV[1];
    k();
    uint32_t c1 = DEV[1], h = 2166136261u;
    for (uint32_t i = 0; i < N; i++) h = (h ^ FB[i]) * 16777619u;
    DEV[2] = id;
    DEV[2] = c1 - c0;
    DEV[2] = h;
}

int main(void) {
    fill();
    measure(1, darken);
    measure(2, key);
    measure(3, bswap);
    return 0;
}
