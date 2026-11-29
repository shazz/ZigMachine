// Tests for the blend modes (HW 1.22.0, machine/video_blend.zig): every channel, alpha and picture
// value of every mode against a reference written with divisions, the identities the ABI promises,
// the span rule of a row, the register decode, and the true-colour key (machine/video_tc.zig).
const std = @import("std");
const memmap = @import("sdk/memmap.zig");
const blend = @import("video_blend.zig");
const tc = @import("video_tc.zig");
const expectEqual = std.testing.expectEqual;

// round(c * a / 255), half up, from the division.
fn premul(c: i32, a: i32) i32 {
    return @divFloor(2 * c * a + 255, 510);
}

fn reference(mode: u2, c: i32, a: i32, d: i32) i32 {
    const p = premul(c, a);
    return switch (mode) {
        memmap.BLEND_ALPHA => p + @divFloor(d * (256 - a), 256),
        memmap.BLEND_ADD => @min(255, d + p),
        memmap.BLEND_SUB => @max(0, d - p),
        memmap.BLEND_MUL => @divFloor(d * (256 - a + p), 256),
    };
}

// Every colour and alpha; the picture at its edges and every 17th value (the gate runs Debug builds).
const DS = [_]u8{ 0, 1, 17, 34, 51, 68, 85, 102, 119, 127, 128, 136, 153, 170, 187, 204, 221, 238, 254, 255 };

test "every mode, colour and alpha follows the reference, over the picture's edges and steps" {
    for (0..4) |m| {
        const mode: u2 = @intCast(m);
        for (0..256) |c| for (0..256) |a| for (DS) |d| {
            const got = blend.channel(mode, @intCast(c), @intCast(a), @intCast(d));
            const want = reference(mode, @intCast(c), @intCast(a), @intCast(d));
            if (got != want) {
                std.debug.print("mode {d} c {d} a {d} d {d}: {d}, want {d}\n", .{ mode, c, a, d, got, want });
                return error.TestExpectedEqual;
            }
        };
    }
}

test "alpha 0 leaves the picture in every mode; white MUL is the identity, black MUL is black" {
    for (0..4) |m| for (0..256) |c| for (0..256) |d| {
        try expectEqual(@as(u8, @intCast(d)), blend.channel(@intCast(m), @intCast(c), 0, @intCast(d)));
    };
    for (0..256) |d| {
        try expectEqual(@as(u8, @intCast(d)), blend.channel(memmap.BLEND_MUL, 255, 255, @intCast(d)));
        try expectEqual(@as(u8, 0), blend.channel(memmap.BLEND_MUL, 0, 255, @intCast(d)));
        try expectEqual(@as(u8, 255), blend.channel(memmap.BLEND_ADD, 255, 255, @intCast(d)));
        try expectEqual(@as(u8, 0), blend.channel(memmap.BLEND_SUB, 255, 255, @intCast(d)));
    }
}

test "a pixel blends R, G and B on their own and writes alpha 255" {
    const src: u32 = 0x80_40_C0_FF; // a 128, B 64, G 192, R 255
    const dst: u32 = 0x00_10_80_F0;
    const got = blend.pixel(memmap.BLEND_ADD, src, dst);
    try expectEqual(@as(u32, 0xFF), got >> 24);
    try expectEqual(@as(u32, @min(255, 0xF0 + 128)), got & 0xFF);
    try expectEqual(@as(u32, @min(255, 0x80 + 96)), got >> 8 & 0xFF);
    try expectEqual(@as(u32, 0x10 + 32), got >> 16 & 0xFF);
}

test "a window line blends only its 640 columns, a full line the row, an undrawn line nothing" {
    const W = memmap.RASTER_WIDTH;
    var src: [W]u32 = @splat(0xFF_40_40_40);
    var dst: [W]u32 = undefined;
    const cases = [_]struct { l: blend.Line, lo: usize, hi: usize }{
        .{ .l = .{ .mode = memmap.BLEND_ADD, .drawn = true }, .lo = memmap.RASTER_BORDER_X, .hi = memmap.RASTER_BORDER_X + memmap.RASTER_VIS_WIDTH },
        .{ .l = .{ .mode = memmap.BLEND_ADD, .drawn = true, .full = true }, .lo = 0, .hi = W },
        .{ .l = .{ .mode = memmap.BLEND_ADD }, .lo = 0, .hi = 0 },
    };
    for (cases) |k| {
        dst = @splat(0xFF_80_80_80);
        blend.mixRow(&dst, &src, k.l);
        for (dst, 0..) |v, x| {
            const want: u32 = if (x >= k.lo and x < k.hi) 0xFF_C0_C0_C0 else 0xFF_40_40_40; // ADD, else opaque ALPHA
            try expectEqual(want, v);
        }
    }
    src[0] = 0; // a transparent pixel keeps the picture under it
    dst = @splat(0xFF_12_34_56);
    blend.mixRow(&dst, &src, .{});
    try expectEqual(@as(u32, 0xFF_12_34_56), dst[0]);
}

test "the BLEND nibbles and the key decode per plane" {
    var regs: [0x80]u8 = @splat(0);
    std.mem.writeInt(u16, regs[memmap.REG_BLEND..][0..2], 0xB_7_2_1, .little); // p3 MUL (+bit 3), p2 MUL+key, p1 SUB, p0 ADD
    std.mem.writeInt(u16, regs[memmap.REG_TC_KEY..][0..2], 0xF81F, .little);
    try expectEqual(@as(u4, 1), blend.nibble(&regs, 0));
    try expectEqual(@as(u4, 2), blend.nibble(&regs, 1));
    try expectEqual(@as(?u16, null), blend.key(&regs, 1));
    try expectEqual(@as(?u16, 0xF81F), blend.key(&regs, 2));
    try expectEqual(@as(?u16, null), blend.key(&regs, 3)); // bit 3 is not the key
    try std.testing.expect(blend.active(&regs));
    regs[memmap.REG_BLEND] = 0x44; // keys alone: no mode, the canvases still show it (alpha 0)
    regs[memmap.REG_BLEND + 1] = 0x44;
    blend.forget();
    try std.testing.expect(!blend.active(&regs));
}

test "a keyed true-colour line writes the key's pixels transparent, before the fade" {
    var src: [6]u8 = undefined;
    for ([_]u16{ 0xF81F, 0x07E0, 0xF81F }, 0..) |px, i| std.mem.writeInt(u16, src[2 * i ..][0..2], px, .little);
    var out: [3]u64 = undefined;
    tc.line(&out, &src, 0, 3, .{ .ctl = 31 }, 0xF81F);
    try expectEqual(@as(u64, 0), out[0]);
    try expectEqual(@as(u64, 0), out[2]);
    try expectEqual(@as(u64, 0xFF000000_FF000000), out[1]); // faded to black, opaque
    tc.line(&out, &src, 0, 3, .{}, null);
    try expectEqual(tc.expand(0xF81F), @as(u32, @truncate(out[0])));
}
