/* Single-precision fdiv.s and fsqrt.s, core against core (tests/test_f64.py): built rv32imf, so the same
 * image runs on the f32-only core and on the D cores, whose 53-bit iterative units serve both formats
 * (and, with vexgen `singlefast`, stop a single-precision operation at the f32 unit's step count).
 * Every pair of the edge values and xorshift operands in every exponent band, in the five rounding
 * modes; each result's bits and fflags go into one hash, which must be the f32 core's.
 *
 * REPORT lines: the vectors, the hash. */
#include <stdint.h>

#define DEV ((volatile uint32_t*)0xf0000000u)
#define N_RAND 3000u

volatile uint32_t zmx_traps;

static const uint32_t EDGE[] = {
    0x00000000u, 0x80000000u, 0x3f800000u, 0xbf800000u, 0x40000000u, 0x3f000000u, 0x3fc00000u, 0x40490fdbu,
    0x7f7fffffu, 0xff7fffffu, 0x00800000u, 0x80800000u, 0x00000001u, 0x007fffffu, 0x80000001u, 0x00400000u,
    0x7f800000u, 0xff800000u, 0x7fc00000u, 0x7f800001u, 0xffc00123u, 0x3eaaaaabu, 0x3f800001u, 0x3f7fffffu,
    0x4b800000u, 0x00ffffffu, 0x01000001u, 0x7e967699u, 0x0da24260u, 0x40400000u, 0x41200000u, 0x3dcccccdu,
};
#define N_EDGE (sizeof EDGE / sizeof EDGE[0])

static uint32_t rng = 0x9e3779b9u, hash = 2166136261u, n;

static uint32_t next(void) {
    rng ^= rng << 13, rng ^= rng >> 17, rng ^= rng << 5;
    return rng;
}

/* A random single whose exponent is in one of five bands (all, around 1, subnormal side, overflow side, middle). */
static uint32_t rnd(void) {
    static const uint8_t BAND[5][2] = {{0, 254}, {124, 131}, {0, 30}, {225, 254}, {140, 170}};
    uint32_t r = next();
    const uint8_t* b = BAND[r % 5];
    uint32_t e = b[0] + (r >> 8) % (uint32_t)(b[1] - b[0] + 1);
    return (r & 0x80000000u) | e << 23 | (next() & 0x7fffffu);
}

static void mix(uint32_t v) { hash = (hash ^ v) * 16777619u; }

static void one(uint32_t rm, uint32_t a, uint32_t b) {
    uint32_t q, s, fq, fs;
    __asm__ volatile("fsrm %[rm]\n fmv.w.x ft0,%[a]\n fmv.w.x ft1,%[b]\n fsflags x0\n fdiv.s ft2,ft0,ft1\n fmv.x.w %[q],ft2\n"
                     "frflags %[fq]\n fsflags x0\n fsqrt.s ft3,ft0\n fmv.x.w %[s],ft3\n frflags %[fs]"
                     : [q] "=&r"(q), [s] "=&r"(s), [fq] "=&r"(fq), [fs] "=&r"(fs)
                     : [rm] "r"(rm), [a] "r"(a), [b] "r"(b)
                     : "ft0", "ft1", "ft2", "ft3");
    mix(q), mix(fq), mix(s), mix(fs);
    n++;
}

int main(void) {
    for (uint32_t rm = 0; rm < 5; rm++) {
        for (uint32_t i = 0; i < N_EDGE; i++)
            for (uint32_t j = 0; j < N_EDGE; j++) one(rm, EDGE[i], EDGE[j]);
        for (uint32_t k = 0; k < N_RAND; k++) {
            uint32_t a = rnd();
            one(rm, a, k & 1 ? (a ^ (next() & 0xfffu)) : rnd()); /* odd: b next to a (a quotient next to 1) */
        }
    }
    __asm__ volatile("fsrm x0");
    DEV[2] = n;
    DEV[2] = hash;
    return (int)zmx_traps;
}
