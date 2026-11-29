/* board.c for the board's SoC (soc/zm_board_mem.py: the z7 bitstream, and
 * soc/hp_sim.py that simulates it). The firmware's state goes to the glass's
 * CART_STATE / CART_BEAT, which the ARM reads over GP0 (0x43c00010 / 14), so a
 * run on the board says how it is doing without a console.
 *
 *   ZM_BOARD  the bitstream: the JTAG UART has no reader, so nothing is printed
 *             (a blocking putc would hang the cart on its first line), and the
 *             end is a spin with CART_STATE = TRAPPED | code << 8.
 *   else      the sim: picolibc's stdio on the sim UART, and $finish. */
#include <stdio.h>

#include "board.h"
#include "bboard.h"
#include "bclock.h"
#include "bmicros.h"
#include "glass_cart.h"
#include "glass_map.h"

static int uart_putc(char c, FILE* f) {
    (void)f;
#ifndef ZM_BOARD
    while (*(volatile uint32_t*)CSR_UART_TXFULL_ADDR) {
    }
    *(volatile uint32_t*)CSR_UART_RXTX_ADDR = (uint8_t)c;
#endif
    return (uint8_t)c;
}

static FILE g_uart = FDEV_SETUP_STREAM(uart_putc, NULL, NULL, _FDEV_SETUP_WRITE);
FILE* const stdin = &g_uart;
FILE* const stdout = &g_uart;
FILE* const stderr = &g_uart;

void board_state(uint32_t state) { *(volatile uint32_t*)CSR_GLASS_CART_STATE_ADDR = state; }

void board_beat(uint32_t frames) { *(volatile uint32_t*)CSR_GLASS_CART_BEAT_ADDR = frames; }

/* The cart's clock divides the cycle counter by the sys clock: ZM_SYS_MHZ when the build names
 * it (the sim's 100; the 80 MHz FPU test bitstream), else, on the board, the N of sys = 1000/N MHz
 * that board_clock_boot measures (bclock.h, R85: one image for KESTREL's and PEREGRINE's clocks). */
#if !defined(ZM_SYS_MHZ) && defined(ZM_BOARD)
#define ZM_CLOCK_MEASURED 1
#elif !defined(ZM_SYS_MHZ)
#define ZM_SYS_MHZ 100u
#endif

_Static_assert(SYSCLK_FROM_TOP > DESK_REZ_FROM_TOP && SYSCLK_FROM_TOP <= KOS_DRIVE_FROM_TOP - KOS_DRIVE_WORDS * 4,
               "the clock word is not in the gap between the desk word and the C: block");

#ifdef ZM_CLOCK_MEASURED
static uint32_t g_clock_n; /* 0 until measured */

/* The cycle counter when FRAME next changes, from frame `f`; traps on no VBL (a stopped scanout). */
static uint32_t next_vbl(uint32_t f) {
    uint32_t t0 = board_cycles();
    while (*(volatile uint32_t*)CSR_ZMV_FRAME_ADDR == f) {
        if (board_cycles() - t0 > BCLOCK_TIMEOUT) board_finish((int)BCLOCK_TRAP_NO_VBL);
    }
    return board_cycles();
}

void board_clock_boot(void) {
    volatile uint32_t* f = (volatile uint32_t*)CSR_ZMV_FRAME_ADDR;
    (void)next_vbl(*f); /* the first whole frame starts at an edge */
    uint32_t f0 = *f, t0 = board_cycles(), t1 = t0;
    for (uint32_t i = 0; i < BCLOCK_FRAMES; i++) t1 = next_vbl(f0 + i);
    uint32_t n = bclock_divider(t1 - t0, BCLOCK_FRAMES);
    if (n == 0) board_finish((int)(BCLOCK_TRAP_OFF_GRID | (((t1 - t0) / BCLOCK_FRAMES / 1000u) & 0xFFFFu)));
    g_clock_n = n;
    *(volatile uint32_t*)(CART_CPU_BASE + DDR_CART_BYTES - SYSCLK_FROM_TOP) = SYSCLK_TAG | n; /* for glass */
}

static uint32_t board_clock_n(void) {
    if (g_clock_n == 0) board_clock_boot(); /* a caller before boot(): measure there and then */
    return g_clock_n;
}

uint32_t board_mhz10(void) { return bclock_mhz10(board_clock_n()); }
#else
void board_clock_boot(void) {}
uint32_t board_mhz10(void) { return 0; }
#endif

/* The cycle counter is 32 bits and wraps every 43 s at 100 MHz: its deltas go into 64 bits,
 * so the microseconds wrap like the browser's (u32, ~71 min), given calls under 43 s apart. */
uint32_t board_micros(void) {
    static uint32_t last;
    static uint64_t total;
    uint32_t now = board_cycles();
    total += (uint32_t)(now - last);
    last = now;
#ifdef ZM_CLOCK_MEASURED
    return bclock_micros(total, board_clock_n());
#else
    return (uint32_t)(total / ZM_SYS_MHZ);
#endif
}

void board_finish(int code) {
    printf("ZM END %d\n", code);
    board_state(code ? ZM_CART_TRAPPED | ((uint32_t)code << ZM_CART_ARG_SHIFT) : ZM_CART_RESET);
#ifndef ZM_BOARD
    while (!*(volatile uint32_t*)CSR_UART_TXEMPTY_ADDR) {
    }
    *(volatile uint32_t*)CSR_SIM_FINISH_FINISH_ADDR = 1;
#endif
    for (;;) {
    }
}

/* picolibc's exit() lands here (main returning, abort, wasm2c's abort()). */
void _exit(int code) { board_finish(code); }
