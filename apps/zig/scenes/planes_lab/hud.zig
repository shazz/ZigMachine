// --------------------------------------------------------------------------
// PLANES LAB: the HUD, six 40-column lines at the top of the top enabled plane.
//
// A line is stored only when its text changed (the numbers are averaged over 30 frames, so about
// twice a second): a STATIC configuration with the HUD on still gets a few stores a second on its
// HUD lines; H turns the HUD off for a plane that receives none. A cart cannot read FRESCO's
// share of the frame (glass measures it on the ARM), so the HUD shows the cart's own time, the
// frame period and what is left of it, and points at F11 (fps) and Shift+F11 (glass's budget page).
// --------------------------------------------------------------------------
const std = @import("std");
const zg = @import("zigos");
const cfg = @import("config.zig");
const menu = @import("menu.zig");
const pat = @import("pattern.zig");
const planes = @import("planes.zig");

pub const COLS = 40;
pub const LINES = planes.HUD_ROWS / 8;
pub const Text = [LINES][COLS]u8;

pub const Stats = struct { cart_us: u32 = 0, period_us: u32 = 0, load_us: u32 = 0 };

pub fn compose(t: *Text, c: cfg.Config, s: Stats, sel: menu.Field, live_list: bool, msg: []const u8) void {
    line(&t[0], "PLANES LAB  N {d}  VRAM {d}K/{d}K", .{ c.n, c.vramBytes() / 1024, cfg.VRAM_BYTES / 1024 });
    var k: [4][]const u8 = undefined;
    var m: [4]u8 = undefined;
    for (0..4) |p| {
        k[p] = c.kinds[p].name();
        m[p] = if (c.enabled(p)) '+' else '-';
    }
    line(&t[1], "{c}0 {s} {c}1 {s} {c}2 {s} {c}3 {s}", .{ m[0], k[0], m[1], k[1], m[2], k[2], m[3], k[3] });
    const rast: []const u8 = if (c.raster == .off) "OFF" else if (c.rasterPlane() == null) "N/A (NO 8-BIT)" else if (c.raster == .hbl) "CPU HBL" else if (live_list) "COPPER LIST" else "COPPER (HBL!)";
    if (c.redraw == .band) line(&t[2], "REDRAW BAND {d}  RASTER {s}", .{ c.band(), rast }) else line(&t[2], "REDRAW {s}  RASTER {s}", .{ @tagName(c.redraw), rast });
    const b = c.blend;
    if (c.blends()) line(&t[3], "LOAD {d} {d}US BLEND {c}{c}{c}{c}{s}", .{ c.load(), s.load_us, b[0].sign(), b[1].sign(), b[2].sign(), b[3].sign(), if (c.key) " KEY" else "" }) else line(&t[3], "LOAD {d} IT {d}US  HUD {s}", .{ c.load(), s.load_us, if (c.hud) "ON" else "OFF" });
    if (s.period_us == 0) {
        line(&t[4], "NO CLOCK (hostMicros 0): READ F11", .{});
    } else {
        const fps10 = 10_000_000 / s.period_us;
        line(&t[4], "CART {d}US FRAME {d}US {d}.{d}FPS", .{ s.cart_us, s.period_us, fps10 / 10, fps10 % 10 });
    }
    if (msg.len != 0) line(&t[5], "{s}", .{msg}) else line(&t[5], "> {s:<9} ARROWS. F11 / SHIFT+F11", .{menu.label(sel)});
}

fn line(out: *[COLS]u8, comptime f: []const u8, args: anytype) void {
    @memset(out, ' ');
    _ = std.fmt.bufPrint(out, f, args) catch {};
    for (out) |*ch| ch.* = std.ascii.toUpper(ch.*);
}

/// Store the lines of `want` that differ from `shown` on the top plane (all of them when `all`).
pub fn flush(os: *zg.ZigOS, pl: *const planes.Plane, p: usize, want: *const Text, shown: *Text, all: bool) void {
    const x0: i16 = if (pl.kind.full()) 40 else 0;
    for (want, shown, 0..) |*w, *s, i| {
        if (!all and std.mem.eql(u8, w, s)) continue;
        s.* = w.*;
        const y: i16 = x0 + @as(i16, @intCast(i * 8));
        if (pl.tc) |fb| text16(fb, os.system_font, w, @intCast(x0), @intCast(y)) else os.printText(&os.lfbs[p], w, x0, y, pat.HUD_INK, pat.HUD_PAPER);
    }
}

// The system font into a true-colour plane: glyph N is 64 bytes at N * 64, 1 = ink.
fn text16(fb: zg.tc.Fb, font: []const u8, s: []const u8, x: usize, y: usize) void {
    for (0..8) |r| {
        const row = fb.row(y + r);
        for (s, 0..) |ch, i| {
            const g = font[@as(usize, ch) * 64 + r * 8 ..][0..8];
            for (g, 0..) |bit, cx| row[x + i * 8 + cx] = if (bit != 0) 0xFFFF else 0;
        }
    }
}
