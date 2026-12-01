// --------------------------------------------------------------------------
// The VU's rv32 program for the VU bench (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md): the
// racer's own geometry source (scenes/racer/vubench.zig) built for the VU core (rv32im, ReleaseFast)
// and run in Verilator by fpga/tests/test_vu_bench.py against the native build (racer_vu_host.zig).
// The track file is linked in as a blob (`vu_track_start` / `vu_track_end`, ld -b binary); the
// testbench's device (fpga/tests/tb/dcache_tb.cpp) gives the cycle counter and the REPORT lines.
// The root is apps/zig/ because the racer's files embed assets under it (carmodel.zig's gt.kcar).
// --------------------------------------------------------------------------
const bench = @import("scenes/racer/vubench.zig");
const build_opts = @import("vu_opts");
/// The core has ZM-X (vexgen `zmx`): the racer's mulsh16 is one custom-0 op (scenes/racer/fx.zig vu_zmx).
pub const vu_zmx = build_opts.zmx;
pub const vu_break_mulsh = build_opts.break_mulsh;

const DEV: usize = 0xf000_0000;
extern const vu_track_start: u8;
extern const vu_track_end: u8;

const Clock = struct {
    pub inline fn now() u32 {
        return @as(*volatile u32, @ptrFromInt(DEV + 4)).*;
    }
};

var mem: [1280 * 1024]u8 align(16) = undefined;

fn report(x: u32) void {
    @as(*volatile u32, @ptrFromInt(DEV + 8)).* = x;
}

export fn main() i32 {
    const lo = @intFromPtr(&vu_track_start);
    const n = @intFromPtr(&vu_track_end) - lo;
    const blob: []align(4) const u8 = @as([*]align(4) const u8, @ptrFromInt(lo))[0..n];
    var out: [bench.POSES * bench.WORDS]u32 = undefined;
    bench.run(Clock, blob, &mem, &out) catch return 1;
    for (out) |x| report(x);
    return 0;
}
