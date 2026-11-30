// --------------------------------------------------------------------------
// OBJ demo: the RADIAL BLUR kernel, integers only (no float per frame).
//
// The object plane's rows 24..175 are boiled down to a 160 x 100 BRIGHTNESS
// layer (rows Y0..Y1 of it), blurred there, and written back doubled to the
// plane under the object. Half resolution because the board pays per pixel:
// a full-size pass is ~64k gathers, this is ~12k, and a blur hides the loss.
//
// The layer is u8 brightness, so averaging two indices averages two
// brightnesses (the palette is a ramp, blurctl.zig). It sits in a 256 x 128
// buffer so ZM-X tex2d (logW 8, logH 7) is the gather's address: one
// instruction on the board, its twin in the browser.
//
// ONE PASS: dst = avg8(base, src zoomed toward the centre by k)
//   - per row a Q16 affine walk: v is the row's constant, u starts at
//     cx + (0 - cx) k and steps by k a pixel (the AFFINE idea with dv = 0);
//   - 4 pixels gathered, packed into a word, ZM-X avg8 (floor, per lane);
//   - k <= 1 pulls every sample toward the centre, so a centre inside the
//     rows keeps every gather inside them (blur_tests.zig proves it).
// The ops are a comptime parameter: the cart passes the ROM's ZM-X imports,
// the native test passes the spec's own bodies (libs/zig/zmx.zig).
// --------------------------------------------------------------------------
pub const W: usize = 160;
pub const Y0: usize = 12; // the object plane's row 24
pub const Y1: usize = 88; // ... up to row 175
pub const STRIDE: usize = 256; // the buffer's row, a power of two for tex2d
pub const WORDS: usize = STRIDE / 4;
pub const BYTES: usize = STRIDE * 128;
pub const LOGW: u4 = 8;
pub const LOGH: u4 = 7;

pub const Centre = struct { x: i32, y: i32 };

/// The centre pulled into the region the layer lives in.
pub fn clampCentre(x: i32, y: i32) Centre {
    return .{ .x = @max(0, @min(x, @as(i32, W) - 1)), .y = @max(@as(i32, Y0), @min(y, @as(i32, Y1) - 1)) };
}

pub fn Kernel(comptime O: type) type {
    return struct {
        /// dst = avg8(base, zoom(src, k)) over rows Y0..Y1; k is Q16, <= 65536.
        pub fn pass(dst: []u32, base: []const u32, src: []const u8, k: i32, c: Centre) void {
            const ustart: i32 = c.x * 65536 + O.mulsh16(-c.x * 65536, k);
            for (Y0..Y1) |y| {
                const dy: i32 = @as(i32, @intCast(y)) - c.y;
                const v: u32 = @bitCast(c.y * 65536 + O.mulsh16(dy * 65536, k));
                var u = ustart;
                for (y * WORDS..y * WORDS + W / 4) |i| {
                    var w: u32 = 0;
                    inline for (0..4) |l| {
                        w |= @as(u32, src[O.tex2d(@bitCast(u), v)]) << (8 * l);
                        u +%= k;
                    }
                    dst[i] = O.avg8(base[i], w);
                }
            }
        }
    };
}

/// The plane's 2 x 2 blocks, each the brightest of its four pixels (a 1-pixel
/// wire line must not blink out), through `lut` (palette index -> brightness).
pub fn down(dst: []u8, plane: [*]const u8, stride: usize, lut: *const [256]u8) void {
    for (Y0..Y1) |y| {
        const r0 = plane + 2 * y * stride;
        const r1 = r0 + stride;
        for (0..W) |x| {
            const a = @max(lut[r0[2 * x]], lut[r0[2 * x + 1]]);
            const b = @max(lut[r1[2 * x]], lut[r1[2 * x + 1]]);
            dst[y * STRIDE + x] = @max(a, b);
        }
    }
}

/// The layer back to the plane, every pixel doubled both ways (a row is
/// written once as words, then copied). `out` is 4-aligned, `stride` a multiple of 4.
pub fn up(out: [*]u8, stride: usize, src: []const u32) void {
    for (Y0..Y1) |y| {
        const row: [*]u32 = @ptrCast(@alignCast(out + 2 * y * stride));
        for (0..W / 4) |i| {
            const w = src[y * WORDS + i];
            const p0 = w & 0xFF;
            const p1 = (w >> 8) & 0xFF;
            const p2 = (w >> 16) & 0xFF;
            const p3 = w >> 24;
            row[2 * i] = p0 * 0x0101 | (p1 * 0x0101) << 16;
            row[2 * i + 1] = p2 * 0x0101 | (p3 * 0x0101) << 16;
        }
        @memcpy(out[(2 * y + 1) * stride ..][0 .. 2 * W], out[2 * y * stride ..][0 .. 2 * W]);
    }
}

/// Q16 of 1 / (1 + s) for s in thousandths: the zoom ladders below (comptime).
fn recip(milli: u32) i32 {
    return @intCast((65536 * 1000 + (1000 + milli) / 2) / (1000 + milli));
}

pub const LEVELS = 3;

/// MULTIPASS: the log ladder 1 + s, 1 + 2s, 1 + 4s a level (s = 3, 5, 8 %):
/// three passes, each averaging the layer with itself zoomed more, so the
/// pixel ends up the mean of 8 samples along its ray (level 2: 1.05 1.10 1.20).
pub const LADDER = [LEVELS][3]i32{
    .{ recip(30), recip(60), recip(120) },
    .{ recip(50), recip(100), recip(200) },
    .{ recip(80), recip(160), recip(320) },
};

/// FEEDBACK: one zoom a frame, 3 / 4.5 / 6 %; the streak is the sum of the frames.
pub const FEEDBACK = [LEVELS]i32{ recip(30), recip(45), recip(60) };
