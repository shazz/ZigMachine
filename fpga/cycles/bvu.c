/* env.hostVuJob on the board (cycles/bvu.h, libs/zig/vu_job.zig's ops, PEREGRINE_VU.md section 7). In an image built
 * ZM_VU=1 (a card whose bitstream has SocParams vu1) it drives VU1's registers at VU_WINDOW: OPEN points the VU at
 * the cart's program (the ZVU header's image, in the cart's memory) and lets it run; KICK posts a job, one at a time;
 * DONE answers once the VU's DONE count reaches k and drops ZIGGY's D-cache (the VU's stores are in DDR: its DONE
 * store waited for them, soc/zm_io_fence.py); FREE says the k-th answer has been drawn; CLOSE stops it. Without
 * ZM_VU every op answers 0: no VU, the cart serves its own jobs. */
#include "bvu.h"

#include "dflush.h"

#define VU_WINDOW 0x95000000u /* soc/zm_vu.py */
enum { R_CTRL, R_PROG, R_PSIZE, R_LIN, R_JOB, R_HEAD, R_DONE, R_FREE, R_CYCLES, R_FAULT, R_ID };
#define VU_ID 0x5A4D5655u /* 'ZMVU' */
#define ZVU_MAGIC 0x50565A4Du /* vu_job.zig Header.magic */
enum { OP_OPEN, OP_KICK, OP_DONE, OP_FREE, OP_CLOSE };

static inline volatile uint32_t* vu_reg(int w) { return (volatile uint32_t*)(uintptr_t)(VU_WINDOW + 4u * (uint32_t)w); }

static uint32_t g_kicked, g_open;

static uint32_t vu_open(uint8_t* mem, uint32_t lin, uint32_t hdr) {
    if (!bvu_job_ok(hdr, lin) || lin - hdr < 16u) return 0;
    const volatile uint32_t* h = (const volatile uint32_t*)(mem + hdr);
    uint32_t prog = hdr + 16u, footprint = h[2];
    if (h[0] != ZVU_MAGIC || h[1] > footprint || !bvu_window_ok(prog, footprint, lin) || *vu_reg(R_ID) != VU_ID) return 0;
    *vu_reg(R_CTRL) = 0; /* reset: HEAD, DONE and FREE back to 0 */
    *vu_reg(R_PROG) = prog;
    *vu_reg(R_PSIZE) = footprint;
    *vu_reg(R_LIN) = lin;
    *vu_reg(R_CTRL) = 1;
    g_kicked = 0, g_open = 1;
    return 1;
}

static uint32_t vu_done(uint32_t k) {
    if (*vu_reg(R_FAULT) >> 31) return 2;
    if (*vu_reg(R_DONE) < k) return 0;
    zm_dflush(); /* the VU's answer is in DDR behind ZIGGY's D-cache */
    return 1;
}

uint32_t board_vu_job(uint8_t* mem, uint64_t mem_size, uint32_t op, uint32_t arg) {
#ifdef ZM_VU
    uint32_t lin = mem_size > 0xFFFFFFFFu ? 0xFFFFFFFFu : (uint32_t)mem_size;
    switch (op) {
    case OP_OPEN: return vu_open(mem, lin, arg);
    case OP_KICK: /* one job in flight: the slot is rewritten only once it was answered */
        if (!g_open || !bvu_job_ok(arg, lin) || *vu_reg(R_DONE) != g_kicked) return 0;
        *vu_reg(R_JOB) = arg; /* an IO store: ZIGGY's fence holds it until the job's words are in DDR */
        g_kicked++;
        return 1;
    case OP_DONE: return g_open ? vu_done(arg) : 0;
    case OP_FREE: if (g_open) *vu_reg(R_FREE) = arg; return g_open;
    case OP_CLOSE: *vu_reg(R_CTRL) = 0; g_open = 0; return 1;
    default: return 0;
    }
#else
    (void)mem, (void)mem_size, (void)op, (void)arg;
    return 0;
#endif
}
