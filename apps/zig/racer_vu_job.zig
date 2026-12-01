// --------------------------------------------------------------------------
// The VU's rv32 program for the racer's geometry job (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md):
// scenes/racer/vujob.zig, the source the cart serves the same job with, built for the VU core (rv32im +
// ZM-X mulsh, ReleaseFast; fpga/tests/vu/build.sh JOB=1). It runs the Job at the address the device
// gives (+24) on the cart's memory (+28 times: the last run is the warm figure), which the VU sees at the cart's own offsets, and REPORTs its error,
// records, breaks and the two phases' cycles. fpga/tests/test_vu_frame.py compares the cart's memory it
// leaves with the cart's own serve of the same job. The root is apps/zig/ (racer_vu.zig says why).
// --------------------------------------------------------------------------
const job = @import("scenes/racer/vujob.zig");
const build_opts = @import("vu_opts");
pub const vu_zmx = build_opts.zmx;
pub const vu_break_mulsh = build_opts.break_mulsh;
pub const vu_break_globals = build_opts.break_globals;

const DEV: usize = 0xf000_0000;
var band_buf: [6144]u16 = undefined; // +32 set: the records' band masks go here (the binning's cost, R103)

fn dev(off: usize) *volatile u32 {
    return @ptrFromInt(DEV + off);
}

export fn main() i32 {
    const j: *job.Job = @ptrFromInt(dev(24).*);
    if (dev(32).* != 0) j.bands = @intCast(@intFromPtr(&band_buf));
    var c0: u32 = 0;
    var c1: u32 = 0;
    var c2: u32 = 0;
    for (0..@max(dev(28).*, 1)) |_| { // the device's runs: the last is the warm one (tilecull's spheres built once a track)
        c0 = dev(4).*;
        const ok = job.geometry(j);
        c1 = dev(4).*;
        if (ok) job.emit(j);
        c2 = dev(4).*;
    }
    j.cycles = c2 -% c0;
    for ([_]u32{ j.err, j.n, j.nbreaks, c1 -% c0, c2 -% c1 }) |x| dev(8).* = x;
    return @intCast(j.err);
}
