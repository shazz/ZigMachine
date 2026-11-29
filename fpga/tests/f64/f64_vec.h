/* RV32D on ZIGGY's PEREGRINE core (tests/test_f64.py): one test vector, shared by the host reference
 * (f64_gen.c, which writes the vectors with the result RISC-V requires) and the core program (f64.c,
 * which runs each one and compares the result bits and the fflags it raised). */
#ifndef F64_VEC_H
#define F64_VEC_H
#include <stdint.h>

/* The ops, in the order f64.c's switch runs them. a, b, c are double bits unless the op says
 * otherwise; an integer or f32 result is in r's low word. */
enum {
    OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_SQRT,
    OP_MADD, OP_MSUB, OP_NMADD, OP_NMSUB, /* rs1 * rs2 +- rs3, fused (one rounding) */
    OP_MIN, OP_MAX, OP_EQ, OP_LT, OP_LE, OP_CLASS,
    OP_SGNJ, OP_SGNJN, OP_SGNJX,
    OP_CVT_W_D, OP_CVT_WU_D, /* double -> int32 / uint32, saturating, rm */
    OP_CVT_D_W, OP_CVT_D_WU, /* a's low word as int32 / uint32 -> double (exact) */
    OP_CVT_S_D, OP_CVT_D_S,  /* double -> f32 bits (rm); a's low word as f32 bits -> double */
    OP_LDST,                 /* fld then fsd of a through memory: every payload kept */
    OP_FLOOR, OP_CEIL, OP_TRUNC, OP_NEAREST, /* cycles/zm_mathd.c, the system table's f64 rounding */
    N_OPS
};

/* fflags bits (the RISC-V order) and the rounding modes the host can set (RMM has no x86 twin). */
enum { FL_NX = 1, FL_UF = 2, FL_OF = 4, FL_DZ = 8, FL_NV = 16 };
enum { RM_RNE = 0, RM_RTZ = 1, RM_RDN = 2, RM_RUP = 3, N_RM = 4 };

typedef struct {
    uint32_t op, rm;
    uint64_t a, b, c, r; /* inputs and the expected result */
    uint32_t flags, pad; /* the expected fflags */
} f64_vec;

#define CANON_D 0x7ff8000000000000ull /* RISC-V's canonical NaNs */
#define CANON_S 0x7fc00000u

/* FNV-1a over 64-bit words: the soft-float / hardware / host three-way hash. */
static inline uint32_t f64_hash(uint32_t h, uint64_t v) {
    for (int i = 0; i < 8; i++) h = (h ^ (uint8_t)(v >> (8 * i))) * 16777619u;
    return h;
}
#define F64_HASH0 2166136261u

/* The vectors the three-way hash covers: what a wasm cart can do with f64 (round to nearest, no
 * flags), written as plain C, so libgcc's soft-float, the FPU and the host must agree bit for bit. */
static inline int f64_hashed(uint32_t op, uint32_t rm) {
    return rm == RM_RNE && (op <= OP_DIV || (op >= OP_EQ && op <= OP_LE) || (op >= OP_CVT_D_W && op <= OP_CVT_D_S));
}

#endif
