/* env.hostVuJob on the board (system table 1.31, libs/zig/vu_job.zig, R85 phase C): force-included into the generated
 * env.c and the system's sys_env.c (cycles/board.mk), where tools/host_bridges.py leaves HOST_VU_JOB answering 0.
 * bvu.c drives VU1's registers (soc/zm_vu_regs.py at VU_WINDOW) in an image built for a bitstream with the VU
 * (ZM_VU=1); in every other image it answers 0 too, and the cart serves its jobs itself. */
#ifndef ZM_BVU_H
#define ZM_BVU_H

#include <stdint.h>

uint32_t board_vu_job(uint8_t* mem, uint64_t mem_size, uint32_t op, uint32_t arg);
#define HOST_VU_JOB(e, op, arg) board_vu_job((e)->memory.data, (e)->memory.size, (op), (arg))

/* The checks, pure (tests/test_bvu.py runs them natively): a program window [prog, prog + footprint) and a job at
 * `job` inside the cart's `lin` bytes, word aligned, nothing wrapping. */
static inline int bvu_window_ok(uint32_t prog, uint32_t footprint, uint32_t lin) {
    return prog != 0 && (prog & 3u) == 0 && footprint >= 16u && footprint <= lin && prog <= lin - footprint;
}
static inline int bvu_job_ok(uint32_t job, uint32_t lin) { return job != 0 && (job & 3u) == 0 && job < lin; }

#endif
