/* ZM-X v3 on the core against its twin (tests/test_zmx3.py, tests/tb/dcache_tb.cpp).
 *
 * zmx2.c's method for the four v3 RGB565 ops (add565s, sub565s, avg565, scale565: funct7 12..15,
 * funct3 0):
 * every pair of 16 edge words then N_RANDOM xorshift32 pairs, checked on the core against
 * cycles/zmx_twin.h and hashed for tests/zmx/zmx3_equiv.zig (libs/zig/zmx3.zig, the spec).
 * Then the paths a v3 op takes through the pipeline: v3 into v3 back to back, v1 (bypassed
 * from EXECUTE in the release core) into v3, v3 into v2 (both from MEMORY), v3 into a store and
 * back, v3 into a branch; then the encodings next to v3 that are none, each of which must trap.
 *
 * REPORT lines: one hash per op, mismatches, traps; on the first mismatch op, a, b, core, twin.
 * Exit 0, 1 (a mismatch), 4 (a wrong trap count). */
#include <stdint.h>

#include "zmx_twin.h"

#define DEV ((volatile uint32_t*)0xf0000000u)
#define N_RANDOM 2048u
#define N_ILLEGAL 6u

volatile uint32_t zmx_traps;

#define ZMX(f3, f7, a, b)                                                                             \
    ({                                                                                                \
        uint32_t r_ = 0xdeadbeefu;                                                                    \
        __asm__ volatile(".insn r CUSTOM_0, %3, %4, %0, %1, %2" : "+r"(r_) : "r"(a), "r"(b), "i"(f3), \
                         "i"(f7));                                                                    \
        r_;                                                                                           \
    })

/* 565 edges: black, white, each channel at its top and at 1, the halves apart, the scalar's 0/127/255 */
static const uint32_t EDGES[16] = {0u,          0xffffffffu, 0xf800f800u, 0x07e007e0u, 0x001f001fu, 0x08210821u,
                                   0xffff0000u, 0x0000ffffu, 0x7befa514u, 0x8410c618u, 0xffu,       0x7fu,
                                   0x10821082u, 0xf81f07e0u, 0x04200010u, 0x12345678u};

static uint32_t rng = 0x2545f491u;
static uint32_t next(void) { /* xorshift32: zmx2_equiv.zig's twin of it */
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}

static uint32_t core(unsigned op, uint32_t a, uint32_t b) {
    switch (op) {
        case 0: return ZMX(0, 12, a, b);
        case 1: return ZMX(0, 13, a, b);
        case 2: return ZMX(0, 14, a, b);
        default: return ZMX(0, 15, a, b);
    }
}

static uint32_t bad;
static void check(unsigned op, uint32_t a, uint32_t b, uint32_t got, uint32_t want) {
    if (got == want) return;
    if (!bad++) {
        uint32_t r[5] = {op, a, b, got, want};
        for (int i = 0; i < 5; i++) DEV[2] = r[i];
    }
}

static uint32_t run_op(unsigned op) {
    uint32_t h = 2166136261u, insn = ((12u + op) << 25) | 0x0bu, want;
    for (uint32_t i = 0; i < 256u + N_RANDOM; i++) {
        uint32_t a = i < 256u ? EDGES[i >> 4] : next(), b = i < 256u ? EDGES[i & 15u] : next();
        uint32_t got = core(op, a, b);
        if (!zmx_eval(insn, a, b, &want)) want = ~got; /* zmx_eval must know every v3 op */
        check(op, a, b, got, want);
        h = (h ^ got) * 16777619u;
    }
    return h;
}

static void chains(void) {
    for (uint32_t i = 0; i < 256u; i++) {
        uint32_t a = next(), b = next(), c = next(), r1, r2, r3, r4, r5;
        volatile uint32_t slot = 0;
        __asm__ volatile(".insn r CUSTOM_0, 0, 12, %0, %1, %2\n .insn r CUSTOM_0, 0, 14, %0, %0, %3"
                         : "=&r"(r1) : "r"(a), "r"(b), "r"(c)); /* v3 -> v3 */
        check(100, a, b, r1, zmx_565(zmx_565(a, b, ZMX_F7_ADD565S), c, ZMX_F7_AVG565));
        __asm__ volatile(".insn r CUSTOM_0, 0, 3, %0, %1, %2\n .insn r CUSTOM_0, 0, 15, %0, %3, %0"
                         : "=&r"(r2) : "r"(a), "r"(b), "r"(c)); /* v1 (EXECUTE) -> v3's scalar */
        check(101, a, b, r2, zmx_565(c, zmx_lanes(a, b, ZMX_F7_ADD8S), ZMX_F7_SCALE565));
        __asm__ volatile(".insn r CUSTOM_0, 0, 13, %0, %1, %2\n .insn r CUSTOM_0, 0, 9, %0, %0, %3"
                         : "=&r"(r3) : "r"(a), "r"(b), "r"(c)); /* v3 -> v2 */
        check(102, a, b, r3, zmx_lanes2(zmx_565(a, b, ZMX_F7_SUB565S), c, ZMX_F7_MAX8U));
        __asm__ volatile(".insn r CUSTOM_0, 0, 14, %0, %2, %3\n sw %0, 0(%1)\n lw %0, 0(%1)"
                         : "=&r"(r4) : "r"(&slot), "r"(a), "r"(b) : "memory"); /* v3 -> store -> load */
        check(103, a, b, r4, zmx_565(a, b, ZMX_F7_AVG565));
        __asm__ volatile("li %0, 0\n .insn r CUSTOM_0, 0, 12, t0, %1, %2\n beq t0, %2, 1f\n li %0, 1\n1:"
                         : "=&r"(r5) : "r"(a), "r"(b) : "t0"); /* v3 -> branch */
        check(104, a, b, r5, zmx_565(a, b, ZMX_F7_ADD565S) != b);
    }
}

/* Encodings next to v3 that are none: each must trap and leave rd alone. */
static void illegal(void) {
    uint32_t a = 0x01020304u, b = 0x05060708u, r[N_ILLEGAL] = {
        ZMX(0, 16, a, b),  /* the next free funct7 */
        ZMX(0, 23, a, b),  /* 0010111 */
        ZMX(1, 12, a, b),  /* add565s funct3 1 */
        ZMX(4, 15, a, b),  /* scale565 funct3 4 */
        ZMX(0, 28, a, b),  /* 0011100: bit 4 set */
        ZMX(0, 76, a, b),  /* 1001100: bit 6 set */
    };
    for (unsigned i = 0; i < N_ILLEGAL; i++) check(200 + i, a, b, r[i], 0xdeadbeefu);
}

int main(void) {
    for (unsigned op = 0; op < 4; op++) DEV[2] = run_op(op);
    chains();
    uint32_t before = zmx_traps;
    illegal();
    uint32_t traps = zmx_traps - before;
    DEV[2] = bad;
    DEV[2] = traps;
    return bad ? 1 : traps != N_ILLEGAL ? 4 : 0;
}
