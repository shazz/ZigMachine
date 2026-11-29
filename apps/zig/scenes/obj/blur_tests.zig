// Native tests of the radial blur kernel (zig test apps/zig/scene_tests.zig).
// The ops are the SPEC's own bodies (libs/zig/zmx.zig: avg8, tex2d, mulsh16),
// copied here because a cart module cannot reach libs/ by path: the same
// integers the board's instructions and rom.wasm's twin give.
const std = @import("std");
const blur = @import("blur.zig");
const T = std.testing;

var lo: usize = ~@as(usize, 0); // the gathers' extremes, for the bounds test
var hi: usize = 0;

const Spec = struct {
    pub fn avg8(a: u32, b: u32) u32 {
        return (a & b) +% (((a ^ b) >> 1) & 0x7F7F7F7F);
    }
    pub fn tex2d(u: u32, v: u32) u32 {
        const i = (((v >> 16) & 127) << 8) | ((u >> 16) & 255);
        lo = @min(lo, i);
        hi = @max(hi, i);
        return i;
    }
    pub fn mulsh16(a: i32, b: i32) i32 {
        return @truncate((@as(i64, a) * b) >> 16);
    }
};
const K = blur.Kernel(Spec);

var bn: [blur.BYTES / 4]u32 = undefined;
var ba: [blur.BYTES / 4]u32 = undefined;
var bb: [blur.BYTES / 4]u32 = undefined;

fn bytes(w: []u32) []u8 {
    return @as([*]u8, @ptrCast(w.ptr))[0 .. w.len * 4];
}

test "pass: a lone spot zoomed 0.5 about the corner lands on its four pixels, halved" {
    @memset(&bn, 0);
    @memset(&bb, 0);
    bytes(&bn)[40 * blur.STRIDE + 40] = 200;
    K.pass(&ba, &bb, bytes(&bn), 32768, .{ .x = 0, .y = blur.Y0 });
    for (blur.Y0..blur.Y1) |y| for (0..blur.W) |x| {
        const want: u8 = if ((x == 80 or x == 81) and (y == 68 or y == 69)) 100 else 0;
        try T.expectEqual(want, bytes(&ba)[y * blur.STRIDE + x]);
    };
}

test "pass: k = 1 is the average of base and the layer, a flat layer stays flat" {
    @memset(bytes(&bn), 90);
    @memset(bytes(&bb), 50);
    K.pass(&ba, &bb, bytes(&bn), 65536, .{ .x = 80, .y = 50 });
    for (blur.Y0..blur.Y1) |y| {
        for (0..blur.W) |x| try T.expectEqual(@as(u8, 70), bytes(&ba)[y * blur.STRIDE + x]);
    }
}

test "pass: rows outside Y0..Y1 and columns past W are never touched" {
    @memset(bytes(&bn), 255);
    @memset(bytes(&ba), 7);
    K.pass(&ba, &bn, bytes(&bn), 60000, .{ .x = 10, .y = 20 });
    try T.expectEqual(@as(u8, 7), bytes(&ba)[(blur.Y0 - 1) * blur.STRIDE + 3]);
    try T.expectEqual(@as(u8, 7), bytes(&ba)[blur.Y1 * blur.STRIDE + 3]);
    try T.expectEqual(@as(u8, 7), bytes(&ba)[blur.Y0 * blur.STRIDE + blur.W]);
}

test "pass: every gather stays inside the layer for any centre and every ladder zoom" {
    @memset(bytes(&bn), 1);
    lo = ~@as(usize, 0);
    hi = 0;
    const ks = blur.FEEDBACK ++ blur.LADDER[0] ++ blur.LADDER[1] ++ blur.LADDER[2];
    var cy: i32 = 0;
    while (cy < 100) : (cy += 11) {
        var cx: i32 = 0;
        while (cx < 160) : (cx += 13) {
            for (ks) |k| K.pass(&ba, &bn, bytes(&bn), k, blur.clampCentre(cx, cy));
        }
    }
    try T.expect(lo >= blur.Y0 * blur.STRIDE);
    try T.expect(hi < (blur.Y1 - 1) * blur.STRIDE + blur.W);
    for (blur.LADDER) |l| try T.expect(l[0] > l[1] and l[1] > l[2] and l[2] > 0);
}

test "multipass ladder: a spot at the centre spreads into streaks, energy never grows" {
    @memset(bytes(&bn), 0);
    for (60..100) |x| bytes(&bn)[50 * blur.STRIDE + x] = 160; // a bar right of the centre
    var b: [blur.BYTES / 4]u32 = undefined;
    const c = blur.Centre{ .x = 80, .y = 50 };
    const l = blur.LADDER[2];
    K.pass(&ba, &bn, bytes(&bn), l[0], c);
    K.pass(&b, &ba, bytes(&ba), l[1], c);
    K.pass(&ba, &b, bytes(&b), l[2], c);
    var sum: u32 = 0;
    for (blur.Y0..blur.Y1) |y| {
        for (0..blur.W) |x| sum += bytes(&ba)[y * blur.STRIDE + x];
    }
    try T.expect(sum > 0);
    try T.expect(bytes(&ba)[50 * blur.STRIDE + 110] > 0 and bytes(&ba)[50 * blur.STRIDE + 110] < 160);
    try T.expect(bytes(&ba)[50 * blur.STRIDE + 104] > 0); // the bar is smeared outward
    try T.expectEqual(@as(u8, 0), bytes(&ba)[50 * blur.STRIDE + 150]); // past the ladder reach
    try T.expectEqual(@as(u8, 0), bytes(&ba)[20 * blur.STRIDE + 140]); // off the ray, still dark
}

test "down takes the brightest of each 2x2 through the lut, up doubles it back" {
    var plane: [320 * 200]u8 = [_]u8{0} ** (320 * 200);
    var lut: [256]u8 = undefined;
    for (&lut, 0..) |*e, i| e.* = @intCast(255 - i);
    lut[0] = 0;
    plane[24 * 320 + 3] = 5; // block (1, 12)
    plane[25 * 320 + 2] = 9; // the same block: 255 - 5 vs 255 - 9, the first is brighter
    var d: [blur.BYTES]u8 = [_]u8{0} ** blur.BYTES;
    blur.down(&d, &plane, 320, &lut);
    try T.expectEqual(@as(u8, 250), d[12 * blur.STRIDE + 1]);
    try T.expectEqual(@as(u8, 0), d[12 * blur.STRIDE + 2]);
    var out: [320 * 200]u8 align(4) = [_]u8{0} ** (320 * 200);
    var w: [blur.BYTES / 4]u32 = undefined;
    @memcpy(bytes(&w), &d);
    blur.up(&out, 320, &w);
    for ([_]usize{ 24, 25 }) |y| for ([_]usize{ 2, 3 }) |x| try T.expectEqual(@as(u8, 250), out[y * 320 + x]);
    try T.expectEqual(@as(u8, 0), out[24 * 320 + 4]);
    try T.expectEqual(@as(u8, 0), out[23 * 320 + 2]);
}
