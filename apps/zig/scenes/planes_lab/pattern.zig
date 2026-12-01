// --------------------------------------------------------------------------
// PLANES LAB: what a plane shows, as tables built once at init. No ZigOS import (config_test.zig).
//
// Every plane draws diagonal stripes, 16 pixels wide, in four bands: plane p owns band p (a ramp in
// its own hue) and leaves the others transparent (8-bit, index 0) or dark (true colour has no colour
// key). So four enabled 8-bit planes interleave and each one can be seen. The stripes move by one
// row a frame: line y of a frame at phase f is ROW (y + f) % PERIOD of the plane's table, copied
// whole. A table row starts at a multiple of the row width, so the copy is word-aligned (a
// misaligned store traps on the board, ~210 cycles) and costs what a cart's own redraw costs.
// --------------------------------------------------------------------------
pub const PERIOD = 64; // 4 bands x 16 pixels
pub const W = 400; // the widest plane
pub const RAMP = 8; // entries 1..8: the plane's own band
pub const HUD_INK: u8 = 14;
pub const HUD_PAPER: u8 = 15;

pub const Rgb = struct { r: u8, g: u8, b: u8 };

/// The stripe's colour at ramp step s (0..7) for plane p's hue: red, green, blue, yellow.
pub fn hue(p: usize, s: usize) Rgb {
    const v: u8 = @intCast(64 + 20 * s);
    return switch (p) {
        0 => .{ .r = v, .g = 32, .b = 32 },
        1 => .{ .r = 32, .g = v, .b = 32 },
        2 => .{ .r = 32, .g = 64, .b = v },
        else => .{ .r = v, .g = v, .b = 32 },
    };
}

/// Pixel x of table row r on plane p: 0 off its band, else 1 + the ramp step.
pub fn index(p: usize, r: usize, x: usize) u8 {
    const u = x + r;
    if ((u / 16) % 4 != p) return 0;
    return @intCast(1 + (u / 2) % RAMP);
}

/// The 8-bit table of plane p: PERIOD rows of W bytes.
pub fn fill8(p: usize, t: []u8) void {
    for (0..PERIOD) |r| {
        for (0..W) |x| t[r * W + x] = index(p, r, x);
    }
}

pub fn rgb565(c: Rgb) u16 {
    return (@as(u16, c.r >> 3) << 11) | (@as(u16, c.g >> 2) << 5) | (c.b >> 3);
}

/// The true-colour table of plane p: its band in its hue, the others a quarter as bright, or
/// `key` (the keyed configuration, HW 1.22.0: they are then transparent).
pub fn fill16(p: usize, t: []u16, key: ?u16) void {
    for (0..PERIOD) |r| {
        for (0..W) |x| {
            const u = x + r;
            const c = hue(p, (u / 2) % RAMP);
            const own = (u / 16) % 4 == p;
            const dark = key orelse rgb565(.{ .r = c.r >> 2, .g = c.g >> 2, .b = c.b >> 2 });
            t[r * W + x] = if (own) rgb565(c) else dark;
        }
    }
}

/// The raster: a 32-line bar in ST colours (nibble * 32) over a dark blue paper, its top at a
/// triangle wave of the frame (2 lines a frame), one colour a PHYSICAL line (0..279).
pub const ROWS = 280;
pub const BAR = 32;
pub const PAPER = Rgb{ .r = 0, .g = 0, .b = 64 };

pub fn barTop(fc: u32) usize {
    const span: u32 = ROWS - BAR;
    const t = (fc * 2) % (2 * span);
    return if (t < span) t else 2 * span - t;
}

pub fn rasterColour(row: usize, top: usize) Rgb {
    if (row < top or row >= top + BAR) return PAPER;
    const k = row - top; // 0..31: up to 7 and back down
    const s: u8 = @intCast(if (k < BAR / 2) k / 2 else (BAR - 1 - k) / 2);
    return .{ .r = 32 * s, .g = 16 * s, .b = 32 * (s / 2) };
}
