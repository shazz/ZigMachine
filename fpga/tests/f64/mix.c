/* FP ops in flight TOGETHER (tests/test_f64.py): f64.c's vectors run one op at a time, so FpuCore's
 * merge never has two results the same clock, and what picks between them is not tested. Here a slow
 * op (fdiv.d, then fsqrt.d) is followed by independent adds and multiplies, single AND double (their
 * rounding shift counts differ: 29 and 0, more for a subnormal result), with 0..MAX_PAD nops between,
 * so every alignment of the divider's and the square root's result with the short pipes' occurs.
 * The reference is the same ops with a store after each (a store waits for its register, and the
 * scheduler is in order: one op in the FPU at a time). Results and fflags must be equal, bit for bit.
 *
 * REPORT lines: the runs, the result words that differ. main() returns the number that differ (0 = pass). */
#include <stdint.h>

#define DEV ((volatile uint32_t*)0xf0000000u)
#define SETS 6
#define MAX_PAD 79

volatile uint32_t zmx_traps;

typedef struct {
    uint64_t d[6]; /* ft0, ft1, ft4, ft5, ft6, ft7: doubles */
    uint32_t s[2]; /* ft2, ft3: singles */
} In;

/* Normal values, then pairs whose products and quotients are subnormal (a non-zero shift count). */
static const In sets[SETS] = {
    {{0x4008000000000000u, 0x401c000000000000u, 0x3ff8000000000001u, 0x400921fb54442d18u, 0x4000000000000000u, 0x3fd5555555555555u}, {0x3fc00001u, 0x40490fdbu}},
    {{0x3ff0000000000001u, 0x3ff0000000000003u, 0x7fe0000000000001u, 0x3fe0000000000003u, 0x4022000000000001u, 0xbff0000000000001u}, {0x00800003u, 0x3f000001u}},
    {{0x0010000000000003u, 0x4000000000000001u, 0x0010000000000007u, 0x3fd0000000000001u, 0x0000000000000009u, 0x0018000000000001u}, {0x00800001u, 0x3e800003u}},
    {{0x0008000000000001u, 0x3ff8000000000001u, 0x2000000000000003u, 0x1ff0000000000005u, 0x3ca0000000000001u, 0x8000000000000001u}, {0x7f7fffffu, 0x7f7ffffeu}},
    {{0x7fefffffffffffffu, 0x0010000000000001u, 0x3ff0000000000001u, 0x7fefffffffffffffu, 0x7fefffffffffffffu, 0x3cb0000000000000u}, {0x00000007u, 0x3f800001u}},
    {{0xc014000000000007u, 0x3fb999999999999au, 0x1e60000000000001u, 0x21a0000000000007u, 0x3fe6a09e667f3bcdu, 0x4340000000000001u}, {0xbf99999au, 0x00ffffffu}},
};

#define LOAD                                                                                              \
    "fld ft0,0(%[in])\n fld ft1,8(%[in])\n fld ft4,16(%[in])\n fld ft5,24(%[in])\n fld ft6,32(%[in])\n fld ft7,40(%[in])\n" \
    "flw ft2,48(%[in])\n flw ft3,52(%[in])\n fsflags x0\n"
#define OP(insn, off, sync) insn "\n" sync("fsd " off "\n")
#define OPS(pad, sync)                                    \
    OP("fdiv.d fa0,ft0,ft1", "fa0,0(%[out])", sync)           \
    ".rept " #pad "\n nop\n .endr\n"                      \
    OP("fadd.s fa1,ft2,ft3", "fa1,8(%[out])", sync)           \
    OP("fmul.d fa2,ft4,ft5", "fa2,16(%[out])", sync)          \
    OP("fsqrt.d fa3,ft6", "fa3,24(%[out])", sync)             \
    OP("fsub.d fa4,ft1,ft7", "fa4,32(%[out])", sync)          \
    OP("fmul.s fa5,ft2,ft3", "fa5,40(%[out])", sync)          \
    OP("fmadd.d fa6,ft0,ft7,ft4", "fa6,48(%[out])", sync)     \
    OP("fadd.d fa7,ft5,ft7", "fa7,56(%[out])", sync)          \
    OP("fdiv.s ft8,ft3,ft2", "ft8,64(%[out])", sync)          \
    OP("fmul.d ft9,ft0,ft1", "ft9,72(%[out])", sync)
#define EACH(x) x
#define NONE(x)
#define ALL "fsd fa0,0(%[out])\n fsd fa1,8(%[out])\n fsd fa2,16(%[out])\n fsd fa3,24(%[out])\n fsd fa4,32(%[out])\n fsd fa5,40(%[out])\n" \
            "fsd fa6,48(%[out])\n fsd fa7,56(%[out])\n fsd ft8,64(%[out])\n fsd ft9,72(%[out])\n"
#define CLOB "ft0", "ft1", "ft2", "ft3", "ft4", "ft5", "ft6", "ft7", "ft8", "ft9", "fa0", "fa1", "fa2", "fa3", "fa4", "fa5", "fa6", "fa7", "memory"
#define N_OUT 10

static uint32_t isolated(const In* in, uint64_t* out) {
    uint32_t flags;
    __asm__ volatile(LOAD OPS(0, EACH) "frflags %[fl]" : [fl] "=&r"(flags) : [in] "r"(in), [out] "r"(out) : CLOB);
    return flags;
}

#define DENSE(pad)                                                                                    \
    static uint32_t dense##pad(const In* in, uint64_t* out) {                                         \
        uint32_t flags;                                                                               \
        __asm__ volatile(LOAD OPS(pad, NONE) ALL "frflags %[fl]" : [fl] "=&r"(flags) : [in] "r"(in), [out] "r"(out) : CLOB); \
        return flags;                                                                                 \
    }
#define X8(a) X(a##0) X(a##1) X(a##2) X(a##3) X(a##4) X(a##5) X(a##6) X(a##7) X(a##8) X(a##9)
#define PADS X(0) X(1) X(2) X(3) X(4) X(5) X(6) X(7) X(8) X(9) X8(1) X8(2) X8(3) X8(4) X8(5) X8(6) X8(7)
#define X(n) DENSE(n)
PADS
#undef X
#define X(n) dense##n,
static uint32_t (*const dense[MAX_PAD + 1])(const In*, uint64_t*) = {PADS};

int main(void) {
    uint32_t runs = 0, bad = 0;
    for (uint32_t s = 0; s < SETS; s++) {
        uint64_t ref[N_OUT], got[N_OUT];
        uint32_t ref_flags = isolated(&sets[s], ref);
        for (uint32_t p = 0; p <= MAX_PAD; p++, runs++) {
            uint32_t flags = dense[p](&sets[s], got);
            for (uint32_t i = 0; i < N_OUT; i++) bad += got[i] != ref[i];
            bad += flags != ref_flags;
        }
    }
    DEV[2] = runs;
    DEV[2] = bad;
    return (int)(bad + zmx_traps);
}
