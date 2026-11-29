// --------------------------------------------------------------------------
// OBJ demo: the TRUE-COLOUR radial blur kernel (PEREGRINE ZM-X v3, integers only).
//
// The 8-bit blur (blur.zig) averages brightness indices through a ramp palette, so a ray can only
// get DIMMER and the glow is one tint. Here the layer is RGB565, two pixels a word, the object's own
// colours go in (no ramp) and the rays ACCUMULATE light:
//
//   ONE PASS: w   = the layer zoomed toward the centre by k (two gathers a word)
//             dst = add565s(avg565(base, w), scale565(w, tail))
//   avg565   (x + y) >> 1 per channel: the smear, as blur.zig's avg8
//   scale565 (x * (s + 1)) >> 8: the zoomed sample's share added back on top
//   add565s  min(x + y, max): adds it, saturating per channel, so a ray is BRIGHTER than its source
//            (a flat layer c leaves a pass as c + c * 3 / 16, a feedback loop settles below the cap)
// FRESCO then ADDs this plane over the object (blurctl.zig), so a ray is the sum of both.
//
// Same 160 x 100 layout as the 8-bit blur (rows Y0..Y1 of blur.zig, a 256 x 128 buffer so ZM-X
// tex2d is the gather's address), u16 a pixel: 64 KB a layer. The ops are a comptime parameter, as
// blur.zig's: the cart passes the ROM's ZM-X imports, the native test the spec's own bodies.
// --------------------------------------------------------------------------
const blur = @import("blur.zig");

pub const W = blur.W;
pub const Y0 = blur.Y0;
pub const Y1 = blur.Y1;
pub const STRIDE = blur.STRIDE; // pixels a row
pub const WORDS = STRIDE / 2; // u32 words a row
pub const PIXELS = STRIDE * 128;
pub const WORD_COUNT = PIXELS / 2;

/// The added share of the zoomed sample (scale565's s): MULTIPASS 1/2, FEEDBACK 1/4 (a feedback loop
/// that added the whole sample every frame would saturate to white).
pub const TAIL_MULTIPASS: u32 = 47; // 3/16: a flat layer is x 1.19 a pass, x 1.7 over the ladder's three
pub const TAIL_FEEDBACK: u32 = 63;
/// The glow's strength on the way out (scale565's s): FRESCO ADDs the plane over the object, so the full
/// layer would burn the object's own faces to white. The layer itself keeps the full 5-bit precision
/// (a dim seed floors away in avg565), only the picture is dimmed.
pub const GAIN: u32 = 127;

pub fn Kernel(comptime O: type) type {
    return struct {
        /// dst = add565s(avg565(base, zoom(src, k)), scale565(zoom(src, k), tail)) over rows Y0..Y1.
        pub fn pass(dst: []u32, base: []const u32, src: []const u16, k: i32, c: blur.Centre, tail: u32) void {
            const ustart: i32 = c.x * 65536 + O.mulsh16(-c.x * 65536, k);
            for (Y0..Y1) |y| {
                const dy: i32 = @as(i32, @intCast(y)) - c.y;
                const v: u32 = @bitCast(c.y * 65536 + O.mulsh16(dy * 65536, k));
                var u = ustart;
                for (y * WORDS..y * WORDS + W / 2) |i| {
                    const p0: u32 = src[O.tex2d(@bitCast(u), v)];
                    u +%= k;
                    const p1: u32 = src[O.tex2d(@bitCast(u), v)];
                    u +%= k;
                    const w = p0 | p1 << 16;
                    dst[i] = O.add565s(O.avg565(base[i], w), O.scale565(w, tail));
                }
            }
        }

        /// The layer to the true-colour plane (`stride` BYTES a row, `out` 4-aligned) at `gain`, every pixel
        /// doubled both ways: a row is written once as words, then copied.
        pub fn up(out: [*]u8, stride: usize, src: []const u32, gain: u32) void {
            for (Y0..Y1) |y| {
                const row: [*]u32 = @ptrCast(@alignCast(out + 2 * y * stride));
                for (0..W / 2) |i| {
                    const w = O.scale565(src[y * WORDS + i], gain);
                    row[2 * i] = (w & 0xFFFF) * 0x10001;
                    row[2 * i + 1] = (w >> 16) * 0x10001;
                }
                @memcpy(out[(2 * y + 1) * stride ..][0 .. 4 * W], out[2 * y * stride ..][0 .. 4 * W]);
            }
        }
    };
}

/// The plane's 2 x 2 blocks, each its brightest pixel (a 1-pixel wire line must not blink out) by
/// `luma` (palette index -> brightness), written as that pixel's own colour `col` (index -> RGB565),
/// two blocks a 32-bit store (dst rows are 4-aligned: STRIDE is even).
pub fn down(dst: []u32, plane: [*]const u8, stride: usize, luma: *const [256]u8, col: *const [256]u16) void {
    for (Y0..Y1) |y| {
        const r0 = plane + 2 * y * stride;
        const r1 = r0 + stride;
        for (0..W / 2) |i| {
            const lo = block(r0, r1, 4 * i, luma, col);
            const hi = block(r0, r1, 4 * i + 2, luma, col);
            dst[y * WORDS + i] = lo | @as(u32, hi) << 16;
        }
    }
}

fn block(r0: [*]const u8, r1: [*]const u8, x: usize, luma: *const [256]u8, col: *const [256]u16) u16 {
    var best = r0[x];
    for ([3]u8{ r0[x + 1], r1[x], r1[x + 1] }) |i| {
        if (luma[i] > luma[best]) best = i;
    }
    return col[best];
}
