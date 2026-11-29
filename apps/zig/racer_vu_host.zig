// --------------------------------------------------------------------------
// The VU bench's native reference (R85 phase C, scenes/racer/vubench.zig): the same racer geometry
// the VU's rv32 program runs (racer_vu.zig), built for the host. Prints `REPORT <word>` lines like
// the core's testbench, cycle words as 0:
//   zig run apps/zig/racer_vu_host.zig -- <track.ktrk>
// --------------------------------------------------------------------------
const std = @import("std");
const bench = @import("scenes/racer/vubench.zig");

const NoClock = struct {
    pub fn now() u32 {
        return 0;
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.Usage;
    const io = init.io;
    const blob = try std.Io.Dir.cwd().readFileAllocOptions(io, args[1], gpa, .limited(4 << 20), .@"4", null);
    defer gpa.free(blob);
    const mem = try gpa.alloc(u8, 4 << 20);
    defer gpa.free(mem);
    var out: [bench.POSES * bench.WORDS]u32 = undefined;
    try bench.run(NoClock, blob, mem, &out);
    var buf: [64]u8 = undefined;
    var w = std.Io.File.stdout().writer(io, &buf);
    for (out) |x| try w.interface.print("REPORT {}\n", .{x});
    try w.interface.flush();
}
