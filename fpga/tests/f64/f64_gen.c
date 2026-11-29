/* Writes tests/f64/'s vectors (tests/test_f64.py): f64_gen <out.h>. For each op and rounding mode,
 * every pair (or triple) of the edge values, then xorshift64 random operands that reach every
 * exponent band (subnormal, around 1 for cancellation, near overflow), each with the result and the
 * fflags f64_ref.c says RISC-V requires. The header also carries the three-way hash (f64_vec.h). */
#include <stdio.h>
#include <stdlib.h>

#include "f64_vec.h"

void f64_ref(f64_vec* v);

static const uint64_t EDGE[] = {
    0x0000000000000000ull, 0x8000000000000000ull, 0x3ff0000000000000ull, 0xbff0000000000000ull, /* +-0, +-1 */
    0x4000000000000000ull, 0x3fe0000000000000ull, 0x3ff8000000000000ull, 0xc00a000000000000ull, /* 2, .5, 1.5, -3.25 */
    0x7fefffffffffffffull, 0xffefffffffffffffull, 0x0010000000000000ull, 0x8010000000000000ull, /* +-max, +-min normal */
    0x0000000000000001ull, 0x000fffffffffffffull, 0x8000000000000001ull, 0x7ff0000000000000ull, /* subnormals, +inf */
    0xfff0000000000000ull, 0x7ff8000000000000ull, 0xfff8000000000123ull, 0x7ff0000000000001ull, /* -inf, qNaNs, sNaN */
    0x400921fb54442d18ull, 0x3fd5555555555555ull, 0x7e37e43c8800759cull, 0x01a56e1fc2f8f359ull, /* pi, 1/3, 1e300, 1e-300 */
};
#define N_EDGE (sizeof EDGE / sizeof EDGE[0])
/* the FMA's edges (cubed): 0, -0, 1, inf, qNaN, sNaN, min subnormal, max */
static const int FMA_EDGE[] = {0, 1, 2, 15, 17, 19, 12, 8};
static const uint32_t INT_EDGE[] = {0, 1, 0xffffffffu, 0x7fffffffu, 0x80000000u, 0x00ffffffu, 0x01000001u, 12345678u};
static const uint32_t F32_EDGE[] = {0, 0x80000000u, 0x3f800000u, 0x7f7fffffu, 0x00000001u, 0x00800000u,
                                    0x7f800000u, 0xff800000u, 0x7fc00000u, 0x7f800001u, 0xffc00123u};

static uint64_t rng = 0x9e3779b97f4a7c15ull;
static uint64_t next(void) {
    rng ^= rng << 13, rng ^= rng >> 7, rng ^= rng << 17;
    return rng;
}

/* A random double whose exponent is in one of five bands. */
static uint64_t rnd(void) {
    static const int BAND[5][2] = {{0, 2047}, {1020, 1027}, {0, 60}, {1985, 2046}, {1050, 1086}};
    uint64_t r = next();
    const int* b = BAND[r % 5];
    uint64_t e = (uint64_t)(b[0] + (int)((r >> 8) % (uint64_t)(b[1] - b[0] + 1)));
    if (e == 2047) e = 2046;
    return (r & 0x8000000000000000ull) | e << 52 | (next() & 0xfffffffffffffull);
}

static FILE* out;
static uint32_t n_vec, hash3 = F64_HASH0;

static void emit(uint32_t op, uint32_t rm, uint64_t a, uint64_t b, uint64_t c) {
    f64_vec v = {op, rm, a, b, c, 0, 0, 0};
    f64_ref(&v);
    if (f64_hashed(op, rm)) hash3 = f64_hash(hash3, v.r);
    fprintf(out, "{%u,%u,0x%016llxull,0x%016llxull,0x%016llxull,0x%016llxull,%u,0},\n", op, rm,
            (unsigned long long)a, (unsigned long long)b, (unsigned long long)c, (unsigned long long)v.r, v.flags);
    n_vec++;
}

static void binary(uint32_t op, uint32_t n_rm, int n_rand) {
    for (uint32_t rm = 0; rm < n_rm; rm++) {
        for (size_t i = 0; i < N_EDGE; i++)
            for (size_t j = 0; j < N_EDGE; j++) emit(op, rm, EDGE[i], EDGE[j], 0);
        for (int k = 0; k < n_rand; k++) {
            uint64_t a = rnd(), b = k & 1 ? (a ^ (next() & 0xfffull)) : rnd(); /* odd: b next to a (cancellation) */
            emit(op, rm, a, b, 0);
        }
    }
}

static void unary(uint32_t op, uint32_t n_rm, int n_rand, uint64_t mask) {
    for (uint32_t rm = 0; rm < n_rm; rm++) {
        for (size_t i = 0; i < N_EDGE; i++) emit(op, rm, EDGE[i], 0, 0);
        for (int k = 0; k < n_rand; k++) emit(op, rm, rnd() & mask, 0, 0);
    }
}

static void fused(uint32_t op) {
    for (uint32_t rm = 0; rm < N_RM; rm++) {
        for (int i = 0; i < 8; i++)
            for (int j = 0; j < 8; j++)
                for (int k = 0; k < 8; k++) emit(op, rm, EDGE[FMA_EDGE[i]], EDGE[FMA_EDGE[j]], EDGE[FMA_EDGE[k]]);
        for (int k = 0; k < 192; k++) {
            uint64_t a = rnd(), b = rnd(), c = rnd();
            if (k & 1) c = (c & 0x800fffffffffffffull) | ((((a >> 52) & 0x7ff) + ((b >> 52) & 0x7ff) - 1023) & 0x7ff) << 52;
            emit(op, rm, a, b, c); /* odd: c near a * b, where one rounding differs from two */
        }
    }
}

/* Doubles around the 32-bit integer range: ties, halves, and just past each end. */
static void to_int(uint32_t op) {
    static const uint64_t NEAR[] = {0x41dfffffffc00000ull, 0x41e0000000000000ull, 0xc1e0000000000000ull,
                                    0xc1e0000000200000ull, 0x41efffffffe00000ull, 0x41f0000000000000ull,
                                    0x3fe0000000000000ull, 0xbfe0000000000000ull, 0x4004000000000000ull,
                                    0xc004000000000000ull, 0xbfd3333333333333ull, 0x41dfffffffe00000ull};
    unary(op, N_RM, 128, ~0ull);
    for (uint32_t rm = 0; rm < N_RM; rm++)
        for (size_t i = 0; i < sizeof NEAR / sizeof NEAR[0]; i++) emit(op, rm, NEAR[i], 0, 0);
}

int main(int argc, char** argv) {
    if (argc != 2 || !(out = fopen(argv[1], "w"))) return fprintf(stderr, "usage: f64_gen <out.h>\n"), 2;
    fprintf(out, "/* GENERATED by tests/f64/f64_gen.c: never edit. */\nstatic const f64_vec VEC[] = {\n");
    for (uint32_t op = OP_ADD; op <= OP_DIV; op++) binary(op, N_RM, 256);
    unary(OP_SQRT, N_RM, 256, 0x7fffffffffffffffull);
    for (uint32_t op = OP_MADD; op <= OP_NMSUB; op++) fused(op);
    for (uint32_t op = OP_MIN; op <= OP_LE; op++) binary(op, 1, 128);
    unary(OP_CLASS, 1, 0, 0);
    for (uint32_t op = OP_SGNJ; op <= OP_SGNJX; op++) binary(op, 1, 0);
    to_int(OP_CVT_W_D), to_int(OP_CVT_WU_D);
    for (uint32_t op = OP_CVT_D_W; op <= OP_CVT_D_WU; op++) {
        for (size_t i = 0; i < sizeof INT_EDGE / sizeof INT_EDGE[0]; i++) emit(op, RM_RNE, INT_EDGE[i], 0, 0);
        for (int k = 0; k < 64; k++) emit(op, RM_RNE, (uint32_t)next(), 0, 0);
    }
    unary(OP_CVT_S_D, N_RM, 256, ~0ull);
    for (size_t i = 0; i < sizeof F32_EDGE / sizeof F32_EDGE[0]; i++) emit(OP_CVT_D_S, RM_RNE, F32_EDGE[i], 0, 0);
    for (int k = 0; k < 128; k++) emit(OP_CVT_D_S, RM_RNE, (uint32_t)next(), 0, 0);
    unary(OP_LDST, 1, 64, ~0ull);
    static const uint64_t HALVES[] = {0x4004000000000000ull, 0xc004000000000000ull, 0x3fe0000000000000ull,
                                      0xbfe0000000000000ull, 0x432fffffffffffffull, 0xbfd3333333333333ull,
                                      0x4330000000000000ull, 0x8000000000000001ull}; /* 2.5, -2.5, .5, -.5, 2^52-.5, -.3, 2^52 */
    for (uint32_t op = OP_FLOOR; op <= OP_NEAREST; op++) {
        unary(op, 1, 128, ~0ull);
        for (size_t i = 0; i < sizeof HALVES / sizeof HALVES[0]; i++) emit(op, RM_RNE, HALVES[i], 0, 0);
    }
    fprintf(out, "};\n#define N_VEC %uu\n#define HASH3 %uu\n", n_vec, hash3);
    return fclose(out) != 0;
}
