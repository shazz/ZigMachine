// ZM-X v2 (zmx.zig min8u / max8u / key8 / perm8) against a byte-at-a-time reference,
// exhaustive over a lane's 256 x 256 operand pairs at every lane position with the other
// lanes random (a lane leaking into its neighbour shows there), plus the edges a cart
// leans on. The RTL is checked against the same bodies (fpga/tests/test_zmx2.py).
const std = @import("std");
const zmx = @import("zmx.zig");
const expectEqual = std.testing.expectEqual;

fn lane(w: u32, i: usize) u8 {
    return @truncate(w >> @intCast(8 * i));
}

fn ref(comptime op: u8, a: u32, b: u32) u32 {
    var r: u32 = 0;
    for (0..4) |i| {
        const x = lane(a, i);
        const y = lane(b, i);
        const l: u8 = switch (op) {
            0 => if (x < y) x else y,
            1 => if (x < y) y else x,
            2 => if (x != 0) x else y,
            else => if (y < 4) lane(a, y) else 0,
        };
        r |= @as(u32, l) << @intCast(8 * i);
    }
    return r;
}

fn exhaustive(comptime op: u8, comptime f: fn (u32, u32) callconv(.@"inline") u32) !void {
    var prng = std.Random.DefaultPrng.init(0x2A5E_0002);
    const rnd = prng.random();
    for (0..4) |li| {
        const sh: u5 = @intCast(8 * li);
        const keep = ~(@as(u32, 0xFF) << sh);
        for (0..256) |x| for (0..256) |y| {
            const a = (rnd.int(u32) & keep) | (@as(u32, @intCast(x)) << sh);
            const b = (rnd.int(u32) & keep) | (@as(u32, @intCast(y)) << sh);
            try expectEqual(ref(op, a, b), f(a, b));
        };
    }
}

test "min8u / max8u / key8 / perm8: every lane pair, every lane, no leak" {
    try exhaustive(0, zmx.min8u);
    try exhaustive(1, zmx.max8u);
    try exhaustive(2, zmx.key8);
    try exhaustive(3, zmx.perm8);
}

test "min8u / max8u are unsigned (0x80 is 128, not -128)" {
    try expectEqual(@as(u32, 0x0001_7F00), zmx.min8u(0x80FF_7F00, 0x0001_80FF));
    try expectEqual(@as(u32, 0x80FF_80FF), zmx.max8u(0x80FF_7F00, 0x0001_80FF));
}

test "key8: colour 0 shows the plane, any other colour (even 0xFF) covers it" {
    try expectEqual(@as(u32, 0xFF22_0144), zmx.key8(0xFF00_0100, 0x1122_3344));
    try expectEqual(@as(u32, 0x1122_3344), zmx.key8(0, 0x1122_3344));
}

test "perm8: reverse, splat, zero-extend; a selector >= 4 gives 0, never a lane" {
    try expectEqual(@as(u32, 0x4433_2211), zmx.perm8(0x1122_3344, zmx.PERM_REV));
    try expectEqual(@as(u32, 0x3333_3333), zmx.perm8(0x1122_3344, 0x0101_0101));
    try expectEqual(@as(u32, 0x0000_0044), zmx.perm8(0x1122_3344, 0x8080_8000));
    try expectEqual(@as(u32, 0), zmx.perm8(0x1122_3344, 0x0404_FF7F)); // 4, 255, 127: out of range
}
