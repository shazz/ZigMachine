/* ZM-X v1's software twin in C (docs/hardware/studies/KESTREL_NEXT_ISA.md 1.2-1.3): the integer
 * semantics the core's ZmXPlugin / ZmMulPlugin implement, written once for the board side.
 * It is what a cart runs where the instructions are absent: the native host and the sim
 * (the cart's env.zm* imports resolve to rom.wasm's twins, libs/zig/zmx.zig, the same
 * integers), and trap.c's illegal-instruction fallback on a bitstream without ZM-X.
 * tests/test_zmx.py runs every op on the core and checks it against this file and
 * against libs/zig/zmx.zig, so the three cannot drift.
 *
 * The encoding (custom-0, opcode 0x0B), the one table every user agrees on:
 *   funct7 1  funct3 0/1  mulsh   bits [47:16] / [46:15] of the signed 64-bit product
 *   funct7 2  funct3 k    funnel  (rs1 >> 8k) | (rs2 << (32 - 8k)), k = 1..3
 *   funct7 3..6 funct3 0  add8s, sub8s, avg8 (floor), add8: four unsigned byte lanes
 *   funct3 7, funct7 = (logW - 3) | (logH - 3) << 3 (bit 6 clear): tex2d
 * ZM-X v2 (PEREGRINE's core; a KESTREL core traps them and trap.c runs this twin):
 *   funct7 8..11 funct3 0  min8u, max8u, key8 (a != 0 ? a : b), perm8 (lane i = a.lane[b.lane[i]], 0 if >= 4)
 * ZM-X v3 (PEREGRINE's core; RGB565, two pixels a word, six channel lanes of 5/6/5 bits):
 *   funct7 12..15 funct3 0 add565s, sub565s (saturating), avg565 (floor), scale565 ((x * (s + 1)) >> 8,
 *   s = the low byte of b) */
#ifndef ZM_ZMX_TWIN_H
#define ZM_ZMX_TWIN_H

#include <stdint.h>

#define ZMX_F7_MULSH 1u
#define ZMX_F7_FUNNEL 2u
#define ZMX_F7_ADD8S 3u
#define ZMX_F7_SUB8S 4u
#define ZMX_F7_AVG8 5u
#define ZMX_F7_ADD8 6u
#define ZMX_F7_MIN8U 8u
#define ZMX_F7_MAX8U 9u
#define ZMX_F7_KEY8 10u
#define ZMX_F7_PERM8 11u
#define ZMX_F7_ADD565S 12u
#define ZMX_F7_SUB565S 13u
#define ZMX_F7_AVG565 14u
#define ZMX_F7_SCALE565 15u
#define ZMX_F3_TEX2D 7u
#define ZMX_DIMS(logw, logh) ((((logw) - 3u) & 7u) | ((((logh) - 3u) & 7u) << 3)) /* tex2d's funct7 */

/* shift 16 (funct3 0) or 15 (funct3 1); an arithmetic shift of the exact product, truncated */
static inline uint32_t zmx_mulsh(uint32_t a, uint32_t b, unsigned shift) {
    return (uint32_t)(uint64_t)(((int64_t)(int32_t)a * (int32_t)b) >> shift);
}

static inline uint32_t zmx_tex2d(uint32_t u, uint32_t v, uint32_t dims) {
    uint32_t logw = (dims & 7u) + 3u, logh = ((dims >> 3) & 7u) + 3u;
    return (((v >> 16) & ((1u << logh) - 1u)) << logw) | ((u >> 16) & ((1u << logw) - 1u));
}

static inline uint32_t zmx_funnel(uint32_t lo, uint32_t hi, unsigned k) { /* k = 1..3 */
    return (lo >> (8u * k)) | (hi << (32u - 8u * k));
}

/* One byte-lane op over the four lanes: op 3 add8s, 4 sub8s, 5 avg8, 6 add8 (the funct7). */
static inline uint32_t zmx_lanes(uint32_t a, uint32_t b, unsigned op) {
    uint32_t r = 0;
    for (unsigned i = 0; i < 32; i += 8) {
        uint32_t x = (a >> i) & 255u, y = (b >> i) & 255u, s = x + y, l;
        if (op == ZMX_F7_ADD8S) l = s > 255u ? 255u : s;
        else if (op == ZMX_F7_SUB8S) l = x > y ? x - y : 0u;
        else if (op == ZMX_F7_AVG8) l = s >> 1;
        else l = s & 255u;
        r |= l << i;
    }
    return r;
}

/* One ZM-X v2 op over the four lanes (funct7 8..11). */
static inline uint32_t zmx_lanes2(uint32_t a, uint32_t b, unsigned op) {
    uint32_t r = 0;
    for (unsigned i = 0; i < 32; i += 8) {
        uint32_t x = (a >> i) & 255u, y = (b >> i) & 255u, l;
        if (op == ZMX_F7_MIN8U) l = x < y ? x : y;
        else if (op == ZMX_F7_MAX8U) l = x < y ? y : x;
        else if (op == ZMX_F7_KEY8) l = x ? x : y;
        else l = y < 4u ? (a >> (8u * y)) & 255u : 0u;
        r |= l << i;
    }
    return r;
}

/* One ZM-X v3 op over the six 565 channels of two pixels (funct7 12..15). */
static inline uint32_t zmx_565(uint32_t a, uint32_t b, unsigned op) {
    static const uint8_t at[6] = {0, 5, 11, 16, 21, 27}, bits[6] = {5, 6, 5, 5, 6, 5};
    uint32_t r = 0, k = (b & 255u) + 1u;
    for (unsigned i = 0; i < 6; i++) {
        uint32_t max = (1u << bits[i]) - 1u, x = (a >> at[i]) & max, y = (b >> at[i]) & max, l;
        if (op == ZMX_F7_ADD565S) l = x + y > max ? max : x + y;
        else if (op == ZMX_F7_SUB565S) l = x > y ? x - y : 0u;
        else if (op == ZMX_F7_AVG565) l = (x + y) >> 1;
        else l = (x * k) >> 8;
        r |= l << at[i];
    }
    return r;
}

/* The op an encoding names, for trap.c: 1 and *rd set, or 0 when it is no ZM-X op (still illegal). */
static inline int zmx_eval(uint32_t insn, uint32_t a, uint32_t b, uint32_t* rd) {
    uint32_t f3 = (insn >> 12) & 7u, f7 = insn >> 25;
    if ((insn & 0x7fu) != 0x0bu) return 0;
    if (f3 == ZMX_F3_TEX2D) return f7 < 64u ? (*rd = zmx_tex2d(a, b, f7), 1) : 0;
    if (f7 == ZMX_F7_MULSH && f3 <= 1u) return *rd = zmx_mulsh(a, b, 16u - f3), 1;
    if (f7 == ZMX_F7_FUNNEL && f3 >= 1u && f3 <= 3u) return *rd = zmx_funnel(a, b, f3), 1;
    if (f7 >= ZMX_F7_ADD8S && f7 <= ZMX_F7_ADD8 && f3 == 0u) return *rd = zmx_lanes(a, b, f7), 1;
    if (f7 >= ZMX_F7_MIN8U && f7 <= ZMX_F7_PERM8 && f3 == 0u) return *rd = zmx_lanes2(a, b, f7), 1;
    if (f7 >= ZMX_F7_ADD565S && f7 <= ZMX_F7_SCALE565 && f3 == 0u) return *rd = zmx_565(a, b, f7), 1;
    return 0;
}

#endif
