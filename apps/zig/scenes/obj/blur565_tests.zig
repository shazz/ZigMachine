// Native tests of the true-colour radial blur kernel (zig test apps/zig/scene_tests.zig). The ops are
// the SPEC of ZM-X v3 (libs/zig/zmx3.zig) written per channel, copied here because a cart module
// cannot reach libs/ by path: the same integers the board's instructions and rom.wasm's twins give.
const std = @import("std");
const blur = @import("blur.zig");
const k = @import("blur565.zig");
const T = std.testing;

fn chan(a: u32, b: u32, comptime f: fn (u32, u32, u32) u32) u32 {
    var r: u32 = 0;
    inline for (.{ .{ 11, 31 }, .{ 5, 63 }, .{ 0, 31 } }) |c| {
        inline for (0..2) |h| {
            const at: u5 = c[0] + 16 * h;
            r |= f((a >> at) & c[1], (b >> at) & c[1], c[1]) << at;
        }
    }
    return r;
}
fn addF(x: u32, y: u32, m: u32) u32 {
    return @min(x + y, m);
}
fn avgF(x: u32, y: u32, _: u32) u32 {
    return (x + y) >> 1;
}
const Spec = struct {
    pub fn add565s(a: u32, b: u32) u32 {
        return chan(a, b, addF);
    }
    pub fn avg565(a: u32, b: u32) u32 {
        return chan(a, b, avgF);
    }
    pub fn scale565(a: u32, s: u32) u32 {
        const m = (s & 0xFF) + 1;
        var r: u32 = 0;
        inline for (.{ .{ 11, 31 }, .{ 5, 63 }, .{ 0, 31 } }) |c| {
            inline for (0..2) |h| {
                const at: u5 = c[0] + 16 * h;
                r |= ((((a >> at) & c[1]) * m) >> 8) << at;
            }
        }
        return r;
    }
    pub fn tex2d(u: u32, v: u32) u32 {
        return (((v >> 16) & 127) << 8) | ((u >> 16) & 255);
    }
    pub fn mulsh16(a: i32, b: i32) i32 {
        return @truncate((@as(i64, a) * b) >> 16);
    }
};
const K = k.Kernel(Spec);

var ln: [k.WORD_COUNT]u32 = undefined;
var la: [k.WORD_COUNT]u32 = undefined;
var lb: [k.WORD_COUNT]u32 = undefined;

fn px(w: []u32) []u16 {
    return @as([*]u16, @ptrCast(w.ptr))[0 .. w.len * 2];
}
fn flat(w: []u32, c: u16) void {
    @memset(px(w), c);
}
const MID = blur.Centre{ .x = 80, .y = 50 };
const C = 0x4208; // R 8, G 16, B 8: a mid grey

test "the test's scale565 is the spec's: 255 keeps, 0 is black, 127 halves (floor)" {
    try T.expectEqual(@as(u32, 0xFFFF_FFFF), Spec.scale565(0xFFFF_FFFF, 255));
    try T.expectEqual(@as(u32, 0), Spec.scale565(0xFFFF_FFFF, 0));
    try T.expectEqual(@as(u32, 15), Spec.scale565(0x1F, 127) & 0x1F);
}

test "pass: a flat layer leaves a pass BRIGHTER (c + c / 4 at TAIL 47: see the exact numbers below), where the 8-bit pass keeps it flat" {
    flat(&ln, C);
    flat(&lb, C);
    K.pass(&la, &lb, px(&ln), 65536, MID, k.TAIL_MULTIPASS);
    for (k.Y0..k.Y1) |y| for (0..k.W) |x| {
        const p = px(&la)[y * k.STRIDE + x];
        try T.expectEqual(@as(u16, 9 << 11 | 19 << 5 | 9), p); // 8 + 1, 16 + 3, 8 + 1: the tail is x * 48 >> 8
    };
}

test "pass: saturates at the channel's max (white stays white), never wraps to black" {
    flat(&ln, 0xFFFF);
    flat(&lb, 0xFFFF);
    K.pass(&la, &lb, px(&ln), 60000, MID, k.TAIL_MULTIPASS);
    for (k.Y0..k.Y1) |y| for (0..k.W) |x| try T.expectEqual(@as(u16, 0xFFFF), px(&la)[y * k.STRIDE + x]);
}

test "feedback: a flat mid layer settles BRIGHTER than it started and BELOW white" {
    flat(&ln, C);
    flat(&la, 0);
    for (0..40) |_| {
        K.pass(&lb, &ln, px(&la), 65536, MID, k.TAIL_FEEDBACK);
        @memcpy(&la, &lb);
    }
    const p = px(&la)[50 * k.STRIDE + 80];
    try T.expect((p >> 11) > 8 and (p >> 11) < 31); // red: more than the source's 8, less than the cap
    try T.expect(((p >> 5) & 63) > 16 and ((p >> 5) & 63) < 63);
    try T.expectEqual(px(&la)[50 * k.STRIDE + 80], px(&la)[70 * k.STRIDE + 20]); // flat in, flat out
}

test "pass: a lone coloured spot streaks outward in its OWN colour, rows outside Y0..Y1 untouched" {
    flat(&ln, 0);
    flat(&lb, 0);
    for (60..100) |x| px(&ln)[50 * k.STRIDE + x] = 0xF800; // a red bar right of the centre
    @memset(px(&la), 7);
    K.pass(&la, &lb, px(&ln), 60000, MID, k.TAIL_MULTIPASS);
    const p = px(&la)[50 * k.STRIDE + 95];
    try T.expect(p != 0 and p & 0x07FF == 0); // red only: no green, no blue invented
    try T.expectEqual(@as(u16, 7), px(&la)[(k.Y0 - 1) * k.STRIDE + 3]);
    try T.expectEqual(@as(u16, 7), px(&la)[k.Y1 * k.STRIDE + 3]);
    try T.expectEqual(@as(u16, 7), px(&la)[k.Y0 * k.STRIDE + k.W]);
}

test "down: each 2x2 block gives its brightest pixel's own colour; transparent = black" {
    var plane: [320 * 200]u8 = [_]u8{0} ** (320 * 200);
    var luma: [256]u8 = [_]u8{0} ** 256;
    var col: [256]u16 = [_]u16{0} ** 256;
    luma[5] = 50;
    luma[9] = 90;
    col[5] = 0x07E0;
    col[9] = 0xF800;
    plane[24 * 320 + 3] = 5; // block (1, 12)
    plane[25 * 320 + 2] = 9; // the brighter one: red
    @memset(&ln, 0);
    k.down(&ln, &plane, 320, &luma, &col);
    try T.expectEqual(@as(u16, 0xF800), px(&ln)[12 * k.STRIDE + 1]);
    try T.expectEqual(@as(u16, 0), px(&ln)[12 * k.STRIDE + 2]);
}

test "up at GAIN dims the glow, 255 keeps it" {
    var out: [640 * 200]u8 align(4) = [_]u8{0} ** (640 * 200);
    flat(&ln, 0xFFFF);
    K.up(&out, 640, &ln, k.GAIN);
    const o: [*]const u16 = @ptrCast(@alignCast(&out));
    try T.expectEqual(@as(u16, 15 << 11 | 31 << 5 | 15), o[60 * 320 + 6]); // x * 128 >> 8
}

test "up doubles every pixel both ways into the 640-byte rows" {
    var out: [640 * 200]u8 align(4) = [_]u8{0} ** (640 * 200);
    @memset(px(&ln), 0);
    px(&ln)[30 * k.STRIDE + 3] = 0x1234;
    px(&ln)[30 * k.STRIDE + 4] = 0x5678;
    K.up(&out, 640, &ln, 255); // gain 255 = identity
    const o: [*]const u16 = @ptrCast(@alignCast(&out));
    for ([_]usize{ 60, 61 }) |y| {
        try T.expectEqual(@as(u16, 0x1234), o[y * 320 + 6]);
        try T.expectEqual(@as(u16, 0x1234), o[y * 320 + 7]);
        try T.expectEqual(@as(u16, 0x5678), o[y * 320 + 8]);
        try T.expectEqual(@as(u16, 0), o[y * 320 + 10]);
    }
    try T.expectEqual(@as(u16, 0), o[62 * 320 + 6]);
}

test "every gather stays inside the layer for any centre and every ladder zoom" {
    flat(&ln, 1);
    flat(&lb, 1);
    const ks = blur.FEEDBACK ++ blur.LADDER[0] ++ blur.LADDER[1] ++ blur.LADDER[2];
    var cy: i32 = 0;
    while (cy < 100) : (cy += 17) {
        var cx: i32 = 0;
        while (cx < 160) : (cx += 19) {
            for (ks) |z| K.pass(&la, &lb, px(&ln), z, blur.clampCentre(cx, cy), k.TAIL_FEEDBACK);
        }
    }
    // every pixel the passes read was 1 (blur.zig's bounds test proves the index range for the same zooms)
    try T.expect(px(&la)[50 * k.STRIDE + 80] >= 1);
}
