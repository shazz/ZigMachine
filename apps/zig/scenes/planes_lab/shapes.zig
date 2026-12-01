// --------------------------------------------------------------------------
// PLANES LAB presets: what each preset's planes show, as pure integer pixel functions (no ZigOS
// import: config_test.zig pins their properties). scenes.zig loops over them once, at build time:
// a preset is STATIC, no store a frame. Plane 0 is an 8-bit picture (`bg`, palette `bgColour`),
// plane 1 a true-colour layer (`layer`, RGB565) that FRESCO blends over it, plane 2 the title.
//   ADD GLOW    dark tiles + two soft light pools (warm, cold) ADDED: the pools light the tiles
//   SUB SHADOW  bright floor, a ball and a panel + their soft shadows SUBTRACTED (darker, not grey)
//   MUL TINT    a test card x a wash: white on the left leaves it, blue to the right, dark below
//   TC KEY      ring picture + a framed true-colour picture with key-coloured HOLES onto the rings
// --------------------------------------------------------------------------
const config = @import("config.zig");
const Scene = config.Scene;

pub const W = 320;
pub const H = 200;
pub const Rgb = struct { r: u8, g: u8, b: u8 };

pub fn rgb565(r: u32, g: u32, b: u32) u16 {
    return @intCast(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
}

fn sq(v: i32) u32 {
    return @intCast(v * v);
}

pub fn isqrt(n: u32) u32 {
    var r: u32 = 0;
    while ((r + 1) * (r + 1) <= n) r += 1;
    return r;
}

/// (R^2 - d^2)^2 / R^4 as 0..255: a smooth pool, 255 at the centre, 0 at and beyond the radius.
fn pool(d2: u32, r: u32) u32 {
    const r2 = r * r;
    if (d2 >= r2) return 0;
    const q: u64 = r2 - d2;
    return @intCast(q * q * 255 / (@as(u64, r2) * r2));
}

fn dist2(x: i32, y: i32, cx: i32, cy: i32) u32 {
    return sq(x - cx) + sq(y - cy);
}

/// 255 inside the rectangle, falling smoothly to 0 `blur` pixels outside it.
fn softRect(x: i32, y: i32, x0: i32, y0: i32, x1: i32, y1: i32, blur: u32) u32 {
    const dx = @max(@max(x0 - x, x - x1), 0);
    const dy = @max(@max(y0 - y, y - y1), 0);
    return pool(sq(dx) + sq(dy), blur);
}

// ---- plane 0, 8-bit ----------------------------------------------------------------------

const BALL = .{ .x = 95, .y = 78, .r = 38 };
const PANEL = .{ .x0 = 200, .y0 = 40, .x1 = 250, .y1 = 80 };

fn inBall(x: i32, y: i32) bool {
    return dist2(x, y, BALL.x, BALL.y) < BALL.r * BALL.r;
}
fn inPanel(x: i32, y: i32) bool {
    return x >= PANEL.x0 and x < PANEL.x1 and y >= PANEL.y0 and y < PANEL.y1;
}

pub fn bg(s: Scene, x: i32, y: i32) u8 {
    return switch (s) {
        .add_glow => if (@mod(x, 16) == 0 or @mod(y, 16) == 0) 3 else 1 + @as(u8, @intCast(@mod(@divFloor(x, 16) + @divFloor(y, 16), 2))),
        .sub_shadow => subBg(x, y),
        .mul_tint => @intCast(1 + @divFloor(x, 40) * 4 + @min(@divFloor(y, 50), 3)),
        .tc_key => @intCast(1 + (isqrt(dist2(x, y, 160, 100)) / 9) % 8),
        .none => 0,
    };
}

fn subBg(x: i32, y: i32) u8 {
    if (inPanel(x, y)) return 11;
    if (inBall(x, y)) {
        const h = isqrt(dist2(x, y, 82, 64)); // the highlight's distance: 0..~70
        const s: u32 = @min(h / 7, 7);
        return @intCast(3 + s);
    }
    return 1 + @as(u8, @intCast(@mod(@divFloor(x, 32) + @divFloor(y, 32), 2)));
}

const BARS = [8]Rgb{
    .{ .r = 255, .g = 255, .b = 255 }, .{ .r = 255, .g = 255, .b = 0 }, .{ .r = 0, .g = 255, .b = 255 }, .{ .r = 0, .g = 255, .b = 0 },
    .{ .r = 255, .g = 0, .b = 255 },   .{ .r = 255, .g = 0, .b = 0 },   .{ .r = 0, .g = 0, .b = 255 },   .{ .r = 255, .g = 140, .b = 0 },
};
const RINGS = [8]Rgb{
    .{ .r = 255, .g = 60, .b = 60 },   .{ .r = 255, .g = 200, .b = 40 }, .{ .r = 120, .g = 255, .b = 60 }, .{ .r = 40, .g = 230, .b = 200 },
    .{ .r = 60, .g = 120, .b = 255 },  .{ .r = 180, .g = 80, .b = 255 }, .{ .r = 255, .g = 90, .b = 200 },  .{ .r = 240, .g = 240, .b = 240 },
};

/// The 8-bit palette entry `i` of scene `s` (entries 0, 14 and 15 are not asked for: the title has its own plane).
pub fn bgColour(s: Scene, i: u8) Rgb {
    const k: usize = i -| 1;
    return switch (s) {
        .add_glow => switch (i) {
            1 => .{ .r = 14, .g = 18, .b = 44 },
            2 => .{ .r = 26, .g = 32, .b = 66 },
            else => .{ .r = 52, .g = 62, .b = 108 },
        },
        .sub_shadow => subColour(i),
        .mul_tint => blk: {
            const c = BARS[k / 4];
            const v: u32 = 255 - 40 * @as(u32, @intCast(k % 4)); // pastels (white mixed in) so a tint shows on every bar
            break :blk .{ .r = pastel(c.r, v), .g = pastel(c.g, v), .b = pastel(c.b, v) };
        },
        .tc_key => RINGS[k % 8],
        .none => .{ .r = 0, .g = 0, .b = 0 },
    };
}

fn pastel(c: u8, v: u32) u8 {
    return @intCast((140 + @as(u32, c) * 115 / 255) * v / 255);
}

fn subColour(i: u8) Rgb {
    return switch (i) {
        1 => .{ .r = 238, .g = 228, .b = 204 },
        2 => .{ .r = 196, .g = 210, .b = 228 },
        11 => .{ .r = 255, .g = 214, .b = 70 },
        else => .{ .r = @intCast(255 - 14 * (i -| 3)), .g = @intCast(190 - 25 * (i -| 3)), .b = @intCast(180 - 24 * (i -| 3)) },
    };
}

// ---- plane 1, true colour ----------------------------------------------------------------

/// A light pool of colour (cr, cg, cb) at strength f (0..255), each channel clamped.
fn lit(f: u32, cr: u32, cg: u32, cb: u32) [3]u32 {
    return .{ cr * f / 255, cg * f / 255, cb * f / 255 };
}

fn glow(x: i32, y: i32) u16 {
    const a = lit(pool(dist2(x, y, 110, 100), 95), 255, 150, 40);
    const b = lit(pool(dist2(x, y, 215, 95), 80), 40, 140, 255);
    return rgb565(@min(a[0] + b[0], 255), @min(a[1] + b[1], 255), @min(a[2] + b[2], 255));
}

/// The amount a shadow subtracts: 0 under the ball and the panel (they stand above it).
fn shadow(x: i32, y: i32) u16 {
    if (inBall(x, y) or inPanel(x, y)) return 0;
    const ex = @divTrunc((x - 125) * 18, 70); // an ellipse 70 x 18 as a circle of radius 18
    const e = pool(sq(ex) + sq(y - 128), 18);
    const r = softRect(x, y, 210, 50, 262, 92, 10);
    const v = @max(e, r) * 125 / 255;
    return rgb565(v, v, v * 7 / 8);
}

fn wash(x: i32, y: i32) u16 {
    const t: u32 = @intCast(@min(@max(x - 60, 0) * 255 / 200, 255));
    const v: u32 = 255 - @as(u32, @intCast(@max(y - 140, 0))) * 2;
    const r = (255 - (255 - 60) * t / 255) * v / 255;
    const g = (255 - (255 - 120) * t / 255) * v / 255;
    const b = 255 * v / 255;
    return rgb565(r, g, b);
}

fn frame(x: i32, y: i32) u16 {
    const r: u32 = @intCast(40 + @divTrunc(x * 200, W));
    const g: u32 = @intCast(70 + @divTrunc(y * 120, H));
    const b: u32 = @intCast(255 - @divTrunc((x + y) * 200, W + H));
    const edge = x < 8 or y < 8 or x >= W - 8 or y >= H - 8;
    return rgb565(if (edge) 250 else r, if (edge) 250 else g, if (edge) 250 else b) | 1;
}

/// A hole: a pixel of the picture left in the key colour.
pub fn hole(x: i32, y: i32) bool {
    if (dist2(x, y, 80, 100) < 35 * 35 or dist2(x, y, 190, 70) < 26 * 26 or dist2(x, y, 250, 145) < 30 * 30) return true;
    if (x >= 120 and x < 170 and y >= 130 and y < 178) return true;
    return @abs(x - 250) + @abs(y - 55) < 28; // a diamond
}

/// Plane 1's pixel of scene `s`; `key` is the colour the true-colour key makes transparent.
pub fn layer(s: Scene, x: i32, y: i32, key: u16) u16 {
    return switch (s) {
        .add_glow => glow(x, y),
        .sub_shadow => shadow(x, y),
        .mul_tint => wash(x, y),
        .tc_key => if (hole(x, y)) key else frame(x, y),
        .none => key,
    };
}
