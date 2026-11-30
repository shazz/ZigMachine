/* What the board's firmware declares in the capability word (docs/hardware/ABI_RULES.md §3/§5), as a
 * pure function of the machine's default word (every unit it emulates) and how this image was built, so
 * tests/test_bcaps.py runs it on the cart core for each image flavour. Bits are machine/sdk/caps.zig's
 * (the test checks the number). ziggy_f64, fresco_blend and vu1 so far: the other bits still read the machine's default.
 * `hw`: what the bitstream answered at boot (bcaps.c's probes, BCAPS_HW_*). */
#ifndef ZM_BCAPS_WORD_H
#define ZM_BCAPS_WORD_H
#include <stdint.h>

#define BCAPS_ZIGGY_F64 7u /* caps.zig Cap.ziggy_f64 */
#define BCAPS_FRESCO_BLEND 10u /* caps.zig Cap.fresco_blend */
#define BCAPS_VU1 9u /* caps.zig Cap.vu1 */
#define BCAPS_HW_BLEND 1u /* the compositor answered the blend probe (bcaps.c) */

/* fresco_blend (HW 1.22.0): only a compositor built with BLEND (PEREGRINE_BLEND, PEREGRINE_ALL_BLEND_SYS111)
 * mixes ADD / SUB / MUL and keys a true-colour plane; on any other the machine's default bit is cleared. */
static inline uint32_t bcaps_blend(uint32_t word, uint32_t hw) {
    return hw & BCAPS_HW_BLEND ? word : word & ~(1u << BCAPS_FRESCO_BLEND);
}

/* ziggy_f64: only a ZM_FPU=2 image (-march=rv32imfd: f64 compiled to the FPU) keeps it, and such an image
 * reaches this point only on a core with D (trap.c zm_f64_check stops it otherwise). Every other image,
 * KESTREL's included, clears it: its f64 is libgcc's soft-float whatever the core has. */
/* vu1: no software host has it (caps.zig EMULATED), so the machine's default word never does; an image built
 * ZM_VU=1 (for a bitstream with SocParams vu1: cycles/bvu.c drives it) declares it, every other clears it. */
static inline uint32_t bcaps_vu(uint32_t word) {
#ifdef ZM_VU
    return word | (1u << BCAPS_VU1);
#else
    return word & ~(1u << BCAPS_VU1);
#endif
}

static inline uint32_t bcaps_declare(uint32_t word, uint32_t hw) {
    word = bcaps_vu(bcaps_blend(word, hw));
#if defined(__riscv_flen) && __riscv_flen == 64
    return word;
#else
    return word & ~(1u << BCAPS_ZIGGY_F64);
#endif
}

#endif
