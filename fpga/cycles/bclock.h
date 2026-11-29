/* The sys clock as the board firmware learns it (R85): measured at boot against the VBL, so one
 * program image is right on every bitstream (KESTREL's 100 MHz, PEREGRINE's 111.1 or 125) and
 * env.hostMicros (bboard.c) stays real microseconds.
 *
 * The board's one PLL makes comp 125, pix 40 and pix5x 200 MHz exactly only at a 1 GHz VCO
 * (soc/zm_clock.py pll_exact), so sys is VCO / N: a frame (zm_vtiming: 1056 x 628 pix clocks, pix =
 * VCO / 25) is 663,168 x 25 / N sys cycles, and microseconds are cycles x N / 1000, exactly. The
 * measured cycles name N; anything off the grid by more than BCLOCK_TOL_PM is refused, never
 * rounded to 100 MHz. Pure arithmetic: tests/test_board_clock.py compiles it for the host. */
#ifndef ZM_BCLOCK_H
#define ZM_BCLOCK_H

#include <stdint.h>

#define BCLOCK_FRAME_PIX 663168u /* rtl/video/zm_vtiming.v H_TOTAL x V_TOTAL */
#define BCLOCK_PIX_N 25u         /* pix = VCO / 25 (40 MHz) */
#define BCLOCK_N_MIN 5u          /* 200 MHz */
#define BCLOCK_N_MAX 20u         /* 50 MHz */
#define BCLOCK_TOL_PM 1u         /* per mille: the edges' jitter is ~1e-5 of two frames */
#define BCLOCK_FRAMES 2u
#define BCLOCK_TIMEOUT 20000000u /* cycles a VBL may take: 3 frames at 200 MHz */
/* board_finish codes (CART_STATE = TRAPPED | code << 8): no VBL within BCLOCK_TIMEOUT; or a frame's
 * cycles (in thousands, the low 16 bits) that name no N: a bitstream off the 1 GHz grid needs
 * ZM_SYS_MHZ (cycles/board.mk). */
#define BCLOCK_TRAP_NO_VBL 0xC10000u
#define BCLOCK_TRAP_OFF_GRID 0xC20000u

/* N for `cycles` sys cycles over `frames` whole frames, 0 when no N in range is within tolerance. */
static inline uint32_t bclock_divider(uint32_t cycles, uint32_t frames) {
    uint64_t num = (uint64_t)frames * BCLOCK_FRAME_PIX * BCLOCK_PIX_N; /* = cycles x N */
    if (cycles == 0 || frames == 0) return 0;
    uint64_t n = (num + cycles / 2) / cycles;
    if (n < BCLOCK_N_MIN || n > BCLOCK_N_MAX) return 0;
    uint64_t got = (uint64_t)cycles * n;
    uint64_t err = got > num ? got - num : num - got;
    return err * 1000u <= num * BCLOCK_TOL_PM ? (uint32_t)n : 0;
}

/* Microseconds in `cycles` at VCO / n: exact (n = 10 is cycles / 100). Wraps like a u32. */
static inline uint32_t bclock_micros(uint64_t cycles, uint32_t n) { return (uint32_t)(cycles * n / 1000u); }
/* sys in MHz x 10 for KOS's POST banner: the 1 GHz VCO / N (N 9: 1111, "111.1 MHZ"; 10: 1000) */
static inline uint32_t bclock_mhz10(uint32_t n) { return n == 0 ? 0u : 10000u / n; }

#endif
