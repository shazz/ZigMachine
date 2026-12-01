// --------------------------------------------------------------------------
// PLANES LAB presets, drawn once into the planes planes.build made (pixel functions: shapes.zig).
// Plane 0 is the 8-bit picture, plane 1 the true-colour layer (its blend mode is the effect), plane 2
// an 8-bit title plane that stays ALPHA whatever plane 1 does, so the name is readable in every mode
// (ADD, SUB, MUL and the key never touch it). Nothing is redrawn after this: the picture is static.
// --------------------------------------------------------------------------
const zg = @import("zigos");
const cfg = @import("config.zig");
const sh = @import("shapes.zig");
const planes = @import("planes.zig");
const ZigOS = zg.ZigOS;
const LogicalFB = zg.LogicalFB;

const INK: u8 = 1;
const SHADOW: u8 = 2;

pub fn paint(os: *ZigOS, c: cfg.Config, pls: *const [cfg.NB_PLANES]planes.Plane) void {
    paintBackground(&os.lfbs[0], c.scene);
    paintLayer(pls[1].tc.?, c.scene);
    paintTitle(os, &os.lfbs[2], c.scene);
}

fn paintBackground(fb: *LogicalFB, s: cfg.Scene) void {
    fb.setPaletteEntry(0, .{ .r = 0, .g = 0, .b = 0, .a = 255 });
    for (1..40) |i| {
        const c = sh.bgColour(s, @intCast(i));
        fb.setPaletteEntry(@intCast(i), .{ .r = c.r, .g = c.g, .b = c.b, .a = 255 });
    }
    for (0..sh.H) |y| {
        for (0..sh.W) |x| fb.fb[y * fb.stride + x] = sh.bg(s, @intCast(x), @intCast(y));
    }
}

fn paintLayer(t: zg.tc.Fb, s: cfg.Scene) void {
    for (0..sh.H) |y| {
        const row = t.row(y);
        for (row, 0..) |*px, x| px.* = sh.layer(s, @intCast(x), @intCast(y), cfg.TC_KEY);
    }
}

fn paintTitle(os: *ZigOS, fb: *LogicalFB, s: cfg.Scene) void {
    fb.setPaletteEntry(0, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    fb.setPaletteEntry(INK, .{ .r = 255, .g = 255, .b = 255, .a = 255 });
    fb.setPaletteEntry(SHADOW, .{ .r = 0, .g = 0, .b = 0, .a = 255 });
    for (0..sh.H) |y| @memset(fb.fb[y * fb.stride ..][0..sh.W], 0);
    text(os, fb, s.title(), 8, 6, 3);
    text(os, fb, s.caption(), 8, 34, 1);
    text(os, fb, "F1-F4 L PRESET  E T Y J BLEND  K KEY", 8, 190, 1);
}

/// `s` at (x, y), each glyph pixel a scale x scale block, outlined in black (readable on every picture).
fn text(os: *ZigOS, fb: *LogicalFB, s: []const u8, x: usize, y: usize, scale: usize) void {
    const o: usize = @max(scale / 2, 1);
    for ([_][2]usize{ .{ 0, 0 }, .{ 2, 0 }, .{ 0, 2 }, .{ 2, 2 }, .{ 1, 0 }, .{ 0, 1 }, .{ 2, 1 }, .{ 1, 2 } }) |d| {
        for (s, 0..) |ch, i| glyph(os, fb, ch, x + d[0] * o + i * 8 * scale - o, y + d[1] * o - o, scale, SHADOW);
    }
    for (s, 0..) |ch, i| glyph(os, fb, ch, x + i * 8 * scale, y, scale, INK);
}

fn glyph(os: *ZigOS, fb: *LogicalFB, ch: u8, x: usize, y: usize, scale: usize, ink: u8) void {
    const g = os.system_font[@as(usize, ch) * 64 ..][0..64];
    for (g, 0..) |bit, k| {
        if (bit == 0) continue;
        const px = x + (k % 8) * scale;
        const py = y + (k / 8) * scale;
        for (0..scale) |dy| {
            if (py + dy >= sh.H) continue;
            for (0..scale) |dx| if (px + dx < sh.W) {
                fb.fb[(py + dy) * fb.stride + px + dx] = ink;
            };
        }
    }
}
