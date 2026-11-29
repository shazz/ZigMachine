// --------------------------------------------------------------------------
// VU1's program in the SoC (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md section 7): the racer's geometry
// server, built like racer_vu_job.zig (rv32im + ZM-X, ReleaseFast; fpga/tests/vu/build.sh SERVE=1) and shipped on
// the cart's own disk; the cart loads it into its memory and the firmware points the VU at it (soc/zm_vu_regs.py:
// PROG, PSIZE, then CTRL.RUN). The loop, on the VU's registers (VU_REGS):
//   wait for HEAD > DONE (a kick) -> drop the D$ (the cart wrote the job and its inputs) -> job k's geometry ->
//   wait for FREE >= k - 1 (ZIGGY drew the last list: it is free) -> the list -> DONE = k (the store waits for every
//   posted store before it: soc/zm_io_fence.py).
// The source the cart serves the same job with (scenes/racer/vujob.zig): a layout or source mismatch is answered
// with err 2 and the cart serves its jobs itself.
// --------------------------------------------------------------------------
const job = @import("scenes/racer/vujob.zig");
const build_opts = @import("vu_opts");
pub const vu_zmx = build_opts.zmx;
pub const vu_break_mulsh = build_opts.break_mulsh;
pub const vu_break_globals = build_opts.break_globals;

const REGS: usize = 0x9F00_0000; // soc/zm_vu.py VU_REGS; words as soc/zm_vu_regs.py
const JOB = 4;
const HEAD = 5;
const DONE = 6;
const FREE = 7;
const CYCLES = 8;

fn reg(w: usize) *volatile u32 {
    return @ptrFromInt(REGS + 4 * w);
}

/// VexRiscv's whole-D$ invalidate (fpga/cycles/dflush.h zm_dflush: MISC-MEM funct3 5, behind two nops).
inline fn dflush() void {
    asm volatile ("nop\n nop\n .word 0x500F" ::: .{ .memory = true });
}

export fn main() i32 {
    var k: u32 = 0; // jobs answered
    while (true) {
        while (reg(HEAD).* == k) {}
        dflush();
        const j: *job.Job = @ptrFromInt(reg(JOB).*);
        const c0 = reg(CYCLES).*;
        const ok = job.geometry(j);
        while (reg(FREE).* < k) {} // job k + 1's list overwrites job k's: ZIGGY freed it once CHISEL drew it
        dflush(); // FREE moved: nothing cached is newer than DDR, but the wait may have read stale lines
        if (ok) job.emit(j);
        j.cycles = reg(CYCLES).* -% c0;
        k += 1;
        reg(DONE).* = k;
    }
}
