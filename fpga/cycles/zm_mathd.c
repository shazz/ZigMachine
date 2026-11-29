/* PEREGRINE's ZM_FPU=2 images (-march=rv32imfd, R85 improvement 5): the system table's f64 rounding (floor,
 * ceil, trunc, nearbyint: wasm's f64.floor/ceil/trunc/nearest, sys_abi.txt `rt`) on the FPU. picolibc's
 * rv32imf/ilp32f multilib (the image ABI, docs/project/DECISIONS.md 2026-11-28) has them as soft-double code
 * (__adddf3 ...); fw.a comes before -lm, so these win. Elsewhere the file is empty.
 *
 * |x| < 2^52: x + copysign(2^52, x) rounds x to an integer in the instruction's own rounding mode, and
 * subtracting it back is exact; the sign is x's (so -0.3 gives -0, as IEEE says). |x| >= 2^52 and inf come
 * back as they are (integers already), a NaN as x + x (the canonical NaN; NV only for an sNaN). The compare
 * is the quiet one (isless), so a quiet NaN raises nothing. fflags
 * are left as they were: these raise no inexact (tests/test_f64.py checks all four against the host). */
#if defined(__riscv_flen) && __riscv_flen == 64
#include <stdint.h>

#define ZM_BIG 4503599627370496.0 /* 2^52 */
#define ZM_ROUND(name, rm)                                                                            \
    double name(double x) {                                                                         \
        if (!__builtin_isless(__builtin_fabs(x), ZM_BIG)) return x != x ? x + x : x;               \
        double s = __builtin_copysign(ZM_BIG, x), y;                                                \
        uint32_t fl;                                                                                \
        __asm__ volatile("frflags %1\n\tfadd.d %0, %2, %3, " rm "\n\tfsub.d %0, %0, %3, " rm         \
                         "\n\tfsflags %1"                                                           \
                         : "=&f"(y), "=&r"(fl)                                                      \
                         : "f"(x), "f"(s));                                                         \
        return __builtin_copysign(y, x);                                                            \
    }
ZM_ROUND(floor, "rdn")
ZM_ROUND(ceil, "rup")
ZM_ROUND(trunc, "rtz")
ZM_ROUND(nearbyint, "rne")
#endif
