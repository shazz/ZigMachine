/* What the board's firmware declares in the capability word (docs/hardware/ABI_RULES.md §3/§5), as a
 * pure function of the machine's default word (every unit it emulates) and how this image was built, so
 * tests/test_bcaps.py runs it on the cart core for each image flavour. Bits are machine/sdk/caps.zig's
 * (the test checks the number). Only ziggy_f64 so far: the other bits still read the machine's default. */
#ifndef ZM_BCAPS_WORD_H
#define ZM_BCAPS_WORD_H
#include <stdint.h>

#define BCAPS_ZIGGY_F64 7u /* caps.zig Cap.ziggy_f64 */

/* ziggy_f64: only a ZM_FPU=2 image (-march=rv32imfd: f64 compiled to the FPU) keeps it, and such an image
 * reaches this point only on a core with D (trap.c zm_f64_check stops it otherwise). Every other image,
 * KESTREL's included, clears it: its f64 is libgcc's soft-float whatever the core has. */
static inline uint32_t bcaps_declare(uint32_t word) {
#if defined(__riscv_flen) && __riscv_flen == 64
    return word;
#else
    return word & ~(1u << BCAPS_ZIGGY_F64);
#endif
}

#endif
