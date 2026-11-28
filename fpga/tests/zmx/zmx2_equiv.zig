// The host half of tests/test_zmx2.py: zmx2.c's vectors, in the same order, through
// libs/zig/zmx.zig (the spec), hashed the same way: one hash per v2 op.
const std = @import("std");
const zmx = @import("zmx");

const N_RANDOM: u32 = 2048;
const EDGES = [16]u32{
    0,          1,          0x7f,       0x80,       0xff,       0x7fffffff, 0x80000000, 0xffffffff,
    0x00ff00ff, 0xff00ff00, 0x01010101, 0x00010203, 0x03020100, 0x04ff0380, 0x0000ffff, 0x12345678,
};

var rng: u32 = 0x2545f491;
fn next() u32 { // xorshift32, as zmx2.c's
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}

fn spec(op: u32, a: u32, b: u32) u32 {
    return switch (op) {
        0 => zmx.min8u(a, b),
        1 => zmx.max8u(a, b),
        2 => zmx.key8(a, b),
        else => zmx.perm8(a, b),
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
