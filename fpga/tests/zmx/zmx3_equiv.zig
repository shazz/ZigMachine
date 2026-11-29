// The host half of tests/test_zmx3.py: zmx3.c's vectors, in the same order, through
// libs/zig/zmx3.zig (the spec), hashed the same way: one hash per v3 op.
const std = @import("std");
const zmx = @import("zmx3");

const N_RANDOM: u32 = 2048;
const EDGES = [16]u32{
    0,          0xffffffff, 0xf800f800, 0x07e007e0, 0x001f001f, 0x08210821, 0xffff0000, 0x0000ffff,
    0x7befa514, 0x8410c618, 0xff,       0x7f,       0x10821082, 0xf81f07e0, 0x04200010, 0x12345678,
};

var rng: u32 = 0x2545f491;
fn next() u32 { // xorshift32, as zmx3.c's
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}

fn spec(op: u32, a: u32, b: u32) u32 {
    return switch (op) {
        0 => zmx.add565s(a, b),
        1 => zmx.sub565s(a, b),
        2 => zmx.avg565(a, b),
        else => zmx.scale565(a, b),
    };
}

pub fn main() void {
    var op: u32 = 0;
    while (op < 4) : (op += 1) {
        var h: u32 = 2166136261;
        var i: u32 = 0;
        while (i < 256 + N_RANDOM) : (i += 1) {
            const a = if (i < 256) EDGES[i >> 4] else next();
            const b = if (i < 256) EDGES[i & 15] else next();
            h = (h ^ spec(op, a, b)) *% 16777619;
        }
        std.debug.print("HASH {d}\n", .{h});
    }
}
