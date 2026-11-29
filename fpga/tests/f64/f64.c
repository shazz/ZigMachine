/* RV32D on the core against the host's reference (tests/test_f64.py, tests/tb/dcache_tb.cpp).
 *
 * Every vector of f64_tab.h (f64_gen.c): frm set to its mode, fflags cleared, the one instruction run,
 * its result bits and fflags compared with the reference. Then the three-way hash: the vectors a wasm
 * cart could compute (f64_vec.h f64_hashed), as plain C. Built for the FPU (-march=rv32imfd) the C is
 * the FPU's; built soft-float (-march=rv32im, F64_SOFT) it is libgcc's, and only the hash runs.
 *
 * Two deviations of VexRiscv's FpuCore (f32 and f64 alike) are counted apart, never failed:
 *   - fmadd/fmsub/fnmadd/fnmsub are not fused (the product is rounded first: up to ~100 ulp after a
 *     cancellation). Nothing emits them: -ffp-contract=off, and wasm has no fma (the images' guard).
 *   - fsgnj/fsgnjn/fsgnjx of a NaN keep the NaN's own sign (FpuCore: `when(!input.rs1.isNan)`), so
 *     -x and fabs(x) of a NaN keep its sign bit. Checked as exactly that: the result is rs1's bits.
 *
 * REPORT lines, in order: the vector count; ten per unexpected mismatch for the first N_SHOWN (op, rm,
 * a hi/lo, result hi/lo, expected hi/lo, flags, expected flags); then the unexpected mismatches, the
 * FMA deviations, the sign-injection deviations, the hash, the chain's hash, traps (start.S counts and skips: a core
 * without D traps on each D instruction). Exit 0, or 1 on a mismatch or a wrong hash. */
#include <stdint.h>

#include "f64_vec.h"
#include "f64_tab.h"

#define DEV ((volatile uint32_t*)0xf0000000u)
#ifndef N_SHOWN
#define N_SHOWN 6u
#endif

volatile uint32_t zmx_traps; /* tests/zmx/start.S's trap counter */
volatile uint32_t f64_irqs; /* irq_start.S's interrupt counter (F64_IRQ builds) */

static void report(uint32_t v) { DEV[2] = v; }
static double d_of(uint64_t b) { double d; __builtin_memcpy(&d, &b, 8); return d; }
static uint64_t bits_of(double d) { uint64_t b; __builtin_memcpy(&b, &d, 8); return b; }

#ifndef F64_SOFT
#define R2(insn) __asm__ volatile(insn " %0, %1, %2" : "=f"(r) : "f"(a), "f"(b))
#define R3(insn) __asm__ volatile(insn " %0, %1, %2, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c))
#define I2(insn) __asm__ volatile(insn " %0, %1, %2" : "=r"(i) : "f"(a), "f"(b))

static volatile uint64_t cell[2];
double floor(double), ceil(double), trunc(double), nearbyint(double); /* cycles/zm_mathd.c, linked in */

/* One vector's op on the FPU; *flags gets the fflags it raised. */
static uint64_t run(const f64_vec* v, uint32_t* flags) {
    double a = d_of(v->a), b = d_of(v->b), c = d_of(v->c), r = 0;
    uint32_t i = 0, w = (uint32_t)v->a;
    float s;
    __asm__ volatile("fsrm %0\n\tfsflags zero" ::"r"(v->rm));
    switch (v->op) {
        case OP_ADD: R2("fadd.d"); break;
        case OP_SUB: R2("fsub.d"); break;
        case OP_MUL: R2("fmul.d"); break;
        case OP_DIV: R2("fdiv.d"); break;
        case OP_SQRT: __asm__ volatile("fsqrt.d %0, %1" : "=f"(r) : "f"(a)); break;
        case OP_MADD: R3("fmadd.d"); break;
        case OP_MSUB: R3("fmsub.d"); break;
        case OP_NMADD: R3("fnmadd.d"); break;
        case OP_NMSUB: R3("fnmsub.d"); break;
        case OP_MIN: R2("fmin.d"); break;
        case OP_MAX: R2("fmax.d"); break;
        case OP_EQ: I2("feq.d"); break;
        case OP_LT: I2("flt.d"); break;
        case OP_LE: I2("fle.d"); break;
        case OP_CLASS: __asm__ volatile("fclass.d %0, %1" : "=r"(i) : "f"(a)); break;
        case OP_SGNJ: R2("fsgnj.d"); break;
        case OP_SGNJN: R2("fsgnjn.d"); break;
        case OP_SGNJX: R2("fsgnjx.d"); break;
        case OP_CVT_W_D: __asm__ volatile("fcvt.w.d %0, %1" : "=r"(i) : "f"(a)); break;
        case OP_CVT_WU_D: __asm__ volatile("fcvt.wu.d %0, %1" : "=r"(i) : "f"(a)); break;
        case OP_CVT_D_W: __asm__ volatile("fcvt.d.w %0, %1" : "=f"(r) : "r"(w)); break;
        case OP_CVT_D_WU: __asm__ volatile("fcvt.d.wu %0, %1" : "=f"(r) : "r"(w)); break;
        case OP_CVT_S_D:
            __asm__ volatile("fcvt.s.d %0, %1" : "=f"(s) : "f"(a));
            __builtin_memcpy(&i, &s, 4);
            break;
        case OP_CVT_D_S:
            __builtin_memcpy(&s, &w, 4);
            __asm__ volatile("fcvt.d.s %0, %1" : "=f"(r) : "f"(s));
            break;
        case OP_FLOOR: r = floor(a); break;
        case OP_CEIL: r = ceil(a); break;
        case OP_TRUNC: r = trunc(a); break;
        case OP_NEAREST: r = nearbyint(a); break;
        default: /* OP_LDST: through a word the D$ holds, then out again */
            cell[0] = v->a;
            __asm__ volatile("fld %0, 0(%1)" : "=f"(r) : "r"(&cell[0]) : "memory");
            __asm__ volatile("fsd %0, 0(%1)" ::"f"(r), "r"(&cell[1]) : "memory");
            r = d_of(cell[1]);
    }
    __asm__ volatile("frflags %0\n\tfsrm zero" : "=r"(*flags));
    int wide = v->op <= OP_MAX || (v->op >= OP_SGNJ && v->op <= OP_SGNJX) || v->op == OP_CVT_D_W ||
               v->op == OP_CVT_D_WU || v->op >= OP_CVT_D_S;
    return wide ? bits_of(r) : i;
}

static uint32_t dev_fma, dev_sgnj;

/* 1 when v's result is one of the two known deviations (header comment), counted. */
static int known(const f64_vec* v, uint64_t got) {
    if (v->op >= OP_MADD && v->op <= OP_NMSUB) return ++dev_fma;
    int nan = (v->a & 0x7fffffffffffffffull) > 0x7ff0000000000000ull;
    if (v->op >= OP_SGNJ && v->op <= OP_SGNJX && nan && got == v->a) return ++dev_sgnj;
    return 0;
}

static uint32_t check(void) {
    uint32_t bad = 0;
    for (uint32_t n = 0; n < N_VEC; n++) {
        const f64_vec* v = &VEC[n];
        uint32_t fl;
        uint64_t got = run(v, &fl);
        if ((got == v->r && fl == v->flags) || known(v, got)) continue;
        if (bad++ >= N_SHOWN) continue;
        const uint32_t row[] = {v->op, v->rm, (uint32_t)(v->a >> 32), (uint32_t)v->a, (uint32_t)(got >> 32),
                                (uint32_t)got, (uint32_t)(v->r >> 32), (uint32_t)v->r, fl, v->flags};
        for (unsigned k = 0; k < sizeof row / sizeof row[0]; k++) report(row[k]);
    }
    return bad;
}
#endif

/* Plain C, as wasm2c writes a cart's f64 (f64_vec.h f64_hashed). */
static uint64_t plain(const f64_vec* v) {
    volatile double a = d_of(v->a), b = d_of(v->b);
    uint32_t w = (uint32_t)v->a;
    float s;
    uint64_t r;
    switch (v->op) {
        case OP_ADD: r = bits_of(a + b); break;
        case OP_SUB: r = bits_of(a - b); break;
        case OP_MUL: r = bits_of(a * b); break;
        case OP_DIV: r = bits_of(a / b); break;
        case OP_EQ: return a == b;
        case OP_LT: return a < b;
        case OP_LE: return a <= b;
        case OP_CVT_D_W: return bits_of((double)(int32_t)w);
        case OP_CVT_D_WU: return bits_of((double)w);
        case OP_CVT_S_D:
            s = (float)a, __builtin_memcpy(&w, &s, 4);
            return (w & 0x7fffffffu) > 0x7f800000u ? CANON_S : w;
        default: /* OP_CVT_D_S */
            __builtin_memcpy(&s, &w, 4), r = bits_of((double)s);
    }
    return (r & 0x7fffffffffffffffull) > 0x7ff0000000000000ull ? CANON_D : r; /* any NaN: the canonical one */
}

/* Back-to-back dependent f64 work through memory (fld -> op -> op -> fsd -> fld), the FPU's hazards and
 * its command path under load: the D build's hash must be the soft build's (tests/test_f64.py). */
static double ring[64];

static uint32_t chain(void) {
    double x = 0.5, y = 1.25, z = -3.0;
    uint32_t h = F64_HASH0;
    for (int i = 0; i < 64; i++) ring[i] = (double)(i - 32) / 7.0;
    for (uint32_t i = 0; i < 4096; i++) {
        x = ring[i & 63] * x + ring[(i * 5) & 63];
        y = x / (y * y + 3.0);
        z = __builtin_fabs(z - y) * 0.75 - x;
        ring[(i * 3) & 63] = z - ring[i & 63];
        if (x > 1e6 || x < -1e6) x = (double)(int32_t)(i & 255) - y;
        h = f64_hash(f64_hash(f64_hash(h, bits_of(x)), bits_of(y)), bits_of(z));
    }
    return h;
}

int main(void) {
    uint32_t bad = 0, h = F64_HASH0;
#ifndef F64_SOFT
    uint32_t mstatus_fs = 1u << 13;
    __asm__ volatile("csrs mstatus, %0" ::"r"(mstatus_fs));
#endif
    report(N_VEC);
#ifndef F64_SOFT
    bad = check();
#endif
    for (uint32_t n = 0; n < N_VEC; n++)
        if (f64_hashed(VEC[n].op, VEC[n].rm)) h = f64_hash(h, plain(&VEC[n]));
    report(bad);
#ifndef F64_SOFT
    report(dev_fma);
    report(dev_sgnj);
#else
    report(0), report(0);
#endif
    report(h);
    report(chain());
    report(zmx_traps);
#ifdef F64_IRQ
    report(f64_irqs);
#endif
    return bad != 0 || h != HASH3;
}
