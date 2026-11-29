// ZM-X v3 (zmx3.zig add565s / sub565s / avg565 / scale565) against a pixel-at-a-time reference
// written from the 565 layout, exhaustive over a channel's value pairs at each of the six channel
// positions with every other bit random (a carry or borrow leaking into a neighbour shows there),
// scale565 over every channel value x every scalar, plus the edges a cart leans on. The RTL is
// checked against the same bodies (fpga/tests/test_zmx3.py).
const std = @import("std");
const zmx = @import("zmx.zig");
const expectEqual = std.testing.expectEqual;

const Px = struct { r: u32, g: u32, b: u32 };

fn unpack(w: u32, h: u5) Px {
    const p = (w >> (16 * h)) & 0xFFFF;
    return .{ .r = p >> 11, .g = (p >> 5) & 63, .b = p & 31 };
}

fn pack(p: Px, h: u5) u32 {
    return ((p.r << 11) | (p.g << 5) | p.b) << (16 * h);
}

fn one(comptime op: u8, x: u32, y: u32, max: u32) u32 {
    return switch (op) {
        0 => @min(x + y, max),
        1 => if (x > y) x - y else 0,
        2 => (x + y) / 2,
        else => x * ((y & 0xFF) + 1) / 256,
    };
}

fn ref(comptime op: u8, a: u32, b: u32) u32 {
    var r: u32 = 0;
    for (0..2) |hh| {
        const h: u5 = @intCast(hh);
        const x = unpack(a, h);
        if (op == 3) {
            r |= pack(.{ .r = one(3, x.r, b, 31), .g = one(3, x.g, b, 63), .b = one(3, x.b, b, 31) }, h);
        } else {
            const y = unpack(b, h);
            r |= pack(.{ .r = one(op, x.r, y.r, 31), .g = one(op, x.g, y.g, 63), .b = one(op, x.b, y.b, 31) }, h);
        }
    }
    return r;
}

const FIELDS = [6][2]u5{ .{ 0, 5 }, .{ 5, 6 }, .{ 11, 5 }, .{ 16, 5 }, .{ 21, 6 }, .{ 27, 5 } };

fn exhaustive(comptime op: u8, comptime f: fn (u32, u32) callconv(.@"inline") u32) !void {
    var prng = std.Random.DefaultPrng.init(0x2A5E_0003);
    const rnd = prng.random();
    for (FIELDS) |fd| {
        const n = @as(u32, 1) << fd[1];
        const keep = ~((n - 1) << fd[0]);
        for (0..n) |x| for (0..n) |y| {
            const a = (rnd.int(u32) & keep) | (@as(u32, @intCast(x)) << fd[0]);
            const b = (rnd.int(u32) & keep) | (@as(u32, @intCast(y)) << fd[0]);
            try expectEqual(ref(op, a, b), f(a, b));
        };
    }
}

test "add565s / sub565s / avg565: every channel pair, every channel, no leak" {
    try exhaustive(0, zmx.add565s);
    try exhaustive(1, zmx.sub565s);
    try exhaustive(2, zmx.avg565);
}

test "scale565: every scalar on random pixel pairs, the high scalar bytes ignored" {
    var prng = std.Random.DefaultPrng.init(0x2A5E_0013);
    const rnd = prng.random();
    for (0..256) |s| for (0..256) |_| {
        const a = rnd.int(u32);
        const hi = rnd.int(u32) & 0xFFFF_FF00;
        try expectEqual(ref(3, a, @intCast(s)), zmx.scale565(a, hi | @as(u32, @intCast(s))));
    };
}

test "add565s saturates each channel at its own top (31, 63, 31)" {
    try expectEqual(@as(u32, 0xFFFF_FFFF), zmx.add565s(0xFFFF_FFFF, 0x0821_0821)); // +1 each: stays white
    try expectEqual(@as(u32, 0xF800_07E0), zmx.add565s(0x8000_0400, 0x7800_03E0)); // red full, green full
    try expectEqual(@as(u32, 0x0000_001F), zmx.add565s(0x0000_0010, 0x0000_0010)); // blue 16+16 -> 31, not into green
}

test "sub565s floors each channel at 0, no borrow into the next" {
    try expectEqual(@as(u32, 0), zmx.sub565s(0x0821_0821, 0xFFFF_FFFF));
    try expectEqual(@as(u32, 0x0800_0000), zmx.sub565s(0x0800_0001, 0x0000_0002)); // blue 1-2 -> 0, red kept
}

test "avg565 floors (a trail decays to black)" {
    try expectEqual(@as(u32, 0), zmx.avg565(0x0821_0821, 0)); // 1+0 -> 0 in every channel
    try expectEqual(@as(u32, 0xFFFF_FFFF), zmx.avg565(0xFFFF_FFFF, 0xFFFF_FFFF));
}

test "scale565: 255 is the identity, 0 is black, 128 halves (floor)" {
    try expectEqual(@as(u32, 0x1234_ABCD), zmx.scale565(0x1234_ABCD, 255));
    try expectEqual(@as(u32, 0), zmx.scale565(0xFFFF_FFFF, 0));
    try expectEqual(@as(u32, 0x7BEF_7BEF), zmx.scale565(0xFFFF_FFFF, 127)); // 31 -> 15, 63 -> 31
}
