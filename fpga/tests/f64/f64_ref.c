/* The host reference for tests/f64/ (tests/test_f64.py): what RISC-V's D extension (unprivileged
 * spec, "D" and "F" chapters) requires of each op, computed on the host's own IEEE hardware (x86 SSE2
 * honours the four directed rounding modes and raises the same five flags). RISC-V's own rules are
 * spelled out where the host differs: a NaN result is the canonical NaN, fmin/fmax are
 * minimumNumber/maximumNumber with -0 < +0, the comparisons' NV rules, fclass, and the saturating
 * float -> int conversions (x86 answers "integer indefinite" instead).
 *
 * Built with -O0 -frounding-math -fsignaling-nans and every operand volatile, so nothing is folded at
 * the default rounding mode. ZM_F64_BREAK=<n> breaks one rule (tests/test_f64.py's break tests). */
#include <fenv.h>
#include <math.h>
#include <string.h>

#include "f64_vec.h"

#ifndef ZM_F64_BREAK
#define ZM_F64_BREAK 0
#endif

static const int ROUND[N_RM] = {FE_TONEAREST, FE_TOWARDZERO, FE_DOWNWARD, FE_UPWARD};

static double d_of(uint64_t b) { double d; memcpy(&d, &b, 8); return d; }
static uint64_t bits_of(double d) { uint64_t b; memcpy(&b, &d, 8); return b; }
static int is_nan(uint64_t b) { return (b & 0x7fffffffffffffffull) > 0x7ff0000000000000ull; }
static int is_snan(uint64_t b) { return is_nan(b) && !(b & 0x0008000000000000ull); }
static int is_snan_s(uint32_t b) { return (b & 0x7fffffffu) > 0x7f800000u && !(b & 0x00400000u); }

static uint32_t host_flags(void) {
    int e = fetestexcept(FE_ALL_EXCEPT);
    return (e & FE_INEXACT ? FL_NX : 0) | (e & FE_UNDERFLOW ? FL_UF : 0) | (e & FE_OVERFLOW ? FL_OF : 0) |
           (e & FE_DIVBYZERO ? FL_DZ : 0) | (e & FE_INVALID ? FL_NV : 0);
}

static uint64_t arith(const f64_vec* v) {
    volatile double a = d_of(v->a), b = d_of(v->b), c = d_of(v->c), r = 0;
    switch (v->op) {
        case OP_ADD: r = a + b; break;
        case OP_SUB: r = a - b; break;
        case OP_MUL: r = a * b; break;
        case OP_DIV: r = a / b; break;
        case OP_SQRT: r = sqrt(a); break;
        case OP_MADD: r = fma(a, b, c); break;
        case OP_MSUB: r = fma(a, b, -c); break;
        case OP_NMADD: r = fma(-a, b, -c); break; /* -(a*b) - c */
        case OP_NMSUB: r = fma(-a, b, c); break;  /* -(a*b) + c */
    }
    uint64_t out = bits_of(r);
    return is_nan(out) ? CANON_D : out;
}

static uint64_t minmax(f64_vec* v) {
    int na = is_nan(v->a), nb = is_nan(v->b), max = v->op == OP_MAX;
    if (is_snan(v->a) || is_snan(v->b)) v->flags |= FL_NV;
    if (na && nb) return CANON_D;
    if (na || nb) return na ? v->b : v->a;
    double a = d_of(v->a), b = d_of(v->b);
    if (a == b) return max ? v->a & v->b : v->a | v->b; /* equal bits, or +0 and -0: -0 is the smaller */
    return (max ? a > b : a < b) ? v->a : v->b;
}

static uint64_t compare(f64_vec* v) {
    int nan = is_nan(v->a) || is_nan(v->b);
    if (v->op == OP_EQ ? is_snan(v->a) || is_snan(v->b) : nan) v->flags |= FL_NV;
    if (nan) return 0;
    double a = d_of(v->a), b = d_of(v->b);
    return v->op == OP_EQ ? a == b : v->op == OP_LT ? a < b : a <= b;
}

static uint64_t fclass(uint64_t b) {
    int neg = (int)(b >> 63);
    uint64_t e = (b >> 52) & 0x7ff, m = b & 0xfffffffffffffull;
    if (e == 0x7ff) return m ? (m >> 51 ? 1u << 9 : 1u << 8) : neg ? 1u << 0 : 1u << 7;
    if (e == 0) return m ? (neg ? 1u << 2 : 1u << 5) : neg ? 1u << 3 : 1u << 4;
    return neg ? 1u << 1 : 1u << 6;
}

/* fcvt.w.d / fcvt.wu.d: round in the mode, then saturate (NV and no NX when out of range or NaN). */
static uint64_t to_int(f64_vec* v) {
    int u = v->op == OP_CVT_WU_D;
    double lo = u ? 0.0 : -2147483648.0, hi = u ? 4294967295.0 : 2147483647.0;
    if (is_nan(v->a)) return v->flags |= FL_NV, u ? 0xffffffffu : 0x7fffffffu;
    volatile double a = d_of(v->a), r = nearbyint(a);
    if (r < lo || r > hi) return v->flags |= FL_NV, (uint32_t)(r < lo ? (u ? 0 : 0x80000000u) : u ? 0xffffffffu : 0x7fffffffu);
    if (r != a) v->flags |= FL_NX;
    return u ? (uint32_t)(double)r : (uint32_t)(int32_t)(double)r;
}

static uint64_t convert(f64_vec* v) {
    uint32_t w = (uint32_t)v->a;
    volatile float f;
    volatile double d;
    switch (v->op) {
        case OP_CVT_D_W: return bits_of((double)(int32_t)w);
        case OP_CVT_D_WU: return bits_of((double)w);
        case OP_CVT_S_D:
            if (is_nan(v->a)) return v->flags |= is_snan(v->a) ? FL_NV : 0, CANON_S;
            d = d_of(v->a), f = (float)d, memcpy(&w, (const void*)&f, 4);
            return w;
        default: /* OP_CVT_D_S */
            if ((w & 0x7fffffffu) > 0x7f800000u) return v->flags |= is_snan_s(w) ? FL_NV : 0, CANON_D;
            memcpy((void*)&f, &w, 4), d = f;
            return bits_of(d);
    }
}

/* floor, ceil, trunc, nearbyint (ties to even): zm_mathd.c's, which raise no flag but NV on an sNaN. */
static uint64_t rounded(f64_vec* v) {
    if (is_nan(v->a)) return v->flags = is_snan(v->a) ? FL_NV : 0, CANON_D;
    volatile double a = d_of(v->a);
    double r = v->op == OP_FLOOR ? floor(a) : v->op == OP_CEIL ? ceil(a) : v->op == OP_TRUNC ? trunc(a) : nearbyint(a);
    return bits_of(r);
}

/* Fills v->r and v->flags for v's op, inputs and rounding mode. */
void f64_ref(f64_vec* v) {
    fesetround(ROUND[v->rm]);
    feclearexcept(FE_ALL_EXCEPT);
    v->flags = 0;
    uint64_t sign = 0x8000000000000000ull;
    switch (v->op) {
        case OP_MIN: case OP_MAX: v->r = minmax(v); break;
        case OP_EQ: case OP_LT: case OP_LE: v->r = compare(v); break;
        case OP_CLASS: v->r = fclass(v->a); break;
        case OP_SGNJ: v->r = (v->a & ~sign) | (v->b & sign); break;
        case OP_SGNJN: v->r = (v->a & ~sign) | (~v->b & sign); break;
        case OP_SGNJX: v->r = v->a ^ (v->b & sign); break;
        case OP_CVT_W_D: case OP_CVT_WU_D: v->r = to_int(v); break;
        case OP_CVT_D_W: case OP_CVT_D_WU: case OP_CVT_S_D: case OP_CVT_D_S: v->r = convert(v); v->flags |= host_flags(); break;
        case OP_LDST: v->r = v->a; break;
        case OP_FLOOR: case OP_CEIL: case OP_TRUNC: case OP_NEAREST: v->r = rounded(v); break;
        default:
            v->r = arith(v), v->flags = host_flags();
            /* RISC-V: inf * 0 + c is invalid even when c is a quiet NaN */
            if (v->op >= OP_MADD && ((fclass(v->a) & 0x81 && fclass(v->b) & 0x18) || (fclass(v->b) & 0x81 && fclass(v->a) & 0x18)))
                v->flags |= FL_NV;
    }
    if (ZM_F64_BREAK == 1 && v->op == OP_MIN && fclass(v->a) & 0x18 && fclass(v->b) & 0x18) v->r = v->a; /* -0 vs +0 */
    if (ZM_F64_BREAK == 2 && v->rm == RM_RUP) fesetround(FE_TONEAREST), v->r = arith(v); /* RUP read as RNE */
    if (ZM_F64_BREAK == 3 && v->op == OP_CVT_W_D && is_nan(v->a)) v->r = 0x80000000u;   /* x86's indefinite */
    fesetround(FE_TONEAREST);
}
