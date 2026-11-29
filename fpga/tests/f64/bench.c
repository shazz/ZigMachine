/* f64 and f32 cycle counts on the core (tests/test_f64_bench.py): dependent chains, as the ZIGGY
 * bench's f32.* / f64.* rows run them (cycles/native/bench/tests_misc.c), timed with the testbench's
 * cycle counter. Built for the D core (-march=rv32imfd) with the image ABI (ilp32f) or ilp32d, so a call
 * that passes and returns a double shows what the ABI costs; and without D (BENCH_F32), for the f32
 * rows on a core with no D, and libgcc's soft f64 on both.
 *
 * REPORT lines: for each row of ROWS, the cycles of N_OPS operations. */
#include <stdint.h>

#define DEV ((volatile uint32_t*)0xf0000000u)
#define N_OPS 1024u

volatile uint32_t zmx_traps;
static volatile uint32_t mem_words[4] __attribute__((aligned(8))) = {0, 0x3ff00000u, 0, 0x3ff00000u};

#define CHAIN(T, insn)                                                              \
    ({                                                                              \
        T x_ = 1, y_ = 1;                                                           \
        uint32_t t_ = DEV[1];                                                       \
        for (uint32_t i_ = 0; i_ < N_OPS / 8; i_++)                                 \
            __asm__ volatile(".rept 8\n\t" insn " %0, %0, %1\n\t.endr" : "+f"(x_) : "f"(y_)); \
        DEV[1] - t_;                                                                \
    })

double __adddf3(double, double); /* libgcc: soft f64, what ZIGGY runs today */
double __muldf3(double, double);
double __divdf3(double, double);

#define SOFT(fn)                                                                  \
    ({                                                                            \
        double x_ = 1, y_ = 1;                                                    \
        __asm__ volatile("" : "+r"(y_));                                          \
        uint32_t t_ = DEV[1];                                                     \
        for (uint32_t i_ = 0; i_ < N_OPS; i_++) x_ = fn(x_, y_);                  \
        __asm__ volatile("" ::"r"(x_));                                           \
        DEV[1] - t_;                                                              \
    })

#ifndef BENCH_F32
__attribute__((noinline)) static double add1(double x) { return x + 1.0; }

/* A wasm f64 load as zm_variant.h's ZM_ALIGNED does it (two lw, then through the stack), summed. */
static uint32_t wasm_loads(void) {
    double s = 0;
    uint32_t t = DEV[1];
    for (uint32_t i = 0; i < N_OPS; i++) {
        double d;
        uint32_t w[2] = {mem_words[(i & 1) * 2], mem_words[(i & 1) * 2 + 1]};
        __builtin_memcpy(&d, w, 8);
        s += d;
    }
    __asm__ volatile("" ::"f"(s));
    return DEV[1] - t;
}

static uint32_t calls(void) {
    double x = 0;
    uint32_t t = DEV[1];
    for (uint32_t i = 0; i < N_OPS; i++) x = add1(x);
    __asm__ volatile("" ::"f"(x));
    return DEV[1] - t;
}
#endif

int main(void) {
    uint32_t fs = 1u << 13;
    __asm__ volatile("csrs mstatus, %0" ::"r"(fs));
    DEV[2] = CHAIN(float, "fadd.s");
    DEV[2] = CHAIN(float, "fmul.s");
    DEV[2] = CHAIN(float, "fdiv.s");
    DEV[2] = CHAIN(float, "fsqrt.s %0, %0\n\t#");
#ifndef __riscv_float_abi_double /* the ilp32d multilib's libgcc has no soft f64 */
    DEV[2] = SOFT(__adddf3);
    DEV[2] = SOFT(__muldf3);
    DEV[2] = SOFT(__divdf3);
#else
    DEV[2] = 0, DEV[2] = 0, DEV[2] = 0;
#endif
#ifndef BENCH_F32
    DEV[2] = CHAIN(double, "fadd.d");
    DEV[2] = CHAIN(double, "fmul.d");
    DEV[2] = CHAIN(double, "fdiv.d");
    DEV[2] = CHAIN(double, "fsqrt.d %0, %0\n\t#");
    DEV[2] = calls();
    DEV[2] = wasm_loads();
#endif
    return 0;
}
