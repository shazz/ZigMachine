// --------------------------------------------------------------------------
// PLANES LAB: the configuration under test and its VRAM bill. No ZigOS import (config_test.zig).
//
// A configuration is: how many planes are enabled (0..4, planes 0..n-1), each plane's kind, how the
// planes are redrawn, the raster, the CPU busy loop, the HUD. The VRAM pool is 1 MiB and ZigOS's
// bump allocator traps when it overflows, so every change is costed here BEFORE the planes are
// rebuilt, and a configuration that does not fit is refused (the old one stays).
// --------------------------------------------------------------------------
const std = @import("std");

pub const NB_PLANES = 4;

/// normal 320x200 8-bit, overscan 400x280 8-bit (borders opened by a copper FLICK), true colour
/// RGB565 320x200 (FB_MODE 5) and 400x280 (FB_MODE 6, borders open by itself).
pub const Kind = enum(u2) {
    normal,
    overscan,
    tc,
    tc_full,

    pub fn name(k: Kind) []const u8 {
        return switch (k) {
            .normal => "NORM",
            .overscan => "OVER",
            .tc => "TC  ",
            .tc_full => "TCF ",
        };
    }
    pub fn truecolor(k: Kind) bool {
        return k == .tc or k == .tc_full;
    }
    /// 400x280 (physical lines) or the 320x200 window.
    pub fn full(k: Kind) bool {
        return k == .overscan or k == .tc_full;
    }
    pub fn width(k: Kind) u16 {
        return if (k.full()) 400 else 320;
    }
    pub fn height(k: Kind) u16 {
        return if (k.full()) 280 else 200;
    }
    /// Buffer bytes ZigOS allocates on top of the plane's 64,000-byte normal buffer.
    pub fn extraBytes(k: Kind) usize {
        return switch (k) {
            .normal => 0,
            .overscan => 400 * 280,
            .tc => 320 * 200 * 2,
            .tc_full => 400 * 280 * 2,
        };
    }
};

/// full: every line of every plane rewritten every frame; static: drawn once, no store a frame;
/// band: `band` lines a frame, the band moving down.
pub const Redraw = enum(u2) { static, full, band };
/// off; copper: the machine applies a list (no CPU a line); hbl: a CPU handler every line.
pub const Raster = enum(u2) { off, copper, hbl };
/// How a plane mixes over the planes below (HW 1.22.0, REG_BLEND's values: zg.blend.Mode).
pub const Blend = enum(u2) {
    alpha,
    add,
    sub,
    mul,

    pub fn sign(b: Blend) u8 {
        return switch (b) {
            .alpha => 'A',
            .add => '+',
            .sub => '-',
            .mul => '*',
        };
    }
};
/// The true-colour planes' key colour when `key` is on: their off-band pixels (pattern.fill16) are drawn in it.
pub const TC_KEY: u16 = 0x0000;

pub const Scene = @import("scene_kind.zig").Scene;

pub const BANDS = [_]u16{ 8, 16, 32, 64, 100 };
/// The busy loop's iterations a frame (an LCG step each).
pub const LOADS = [_]u32{ 0, 25_000, 50_000, 100_000, 200_000, 400_000, 800_000, 1_600_000 };

pub const VRAM_BYTES: usize = 1024 * 1024;
pub const NORMAL_BYTES: usize = 320 * 200;
/// zg.copper's list (LIST_WORDS = 280 * (2 + 2 * 4) + 1 words) + its 16-byte alignment.
pub const LIST_BYTES: usize = (280 * 10 + 1) * 4 + 16;

pub const Config = struct {
    n: u8 = 1,
    kinds: [NB_PLANES]Kind = .{ .normal, .normal, .normal, .normal },
    redraw: Redraw = .static,
    band_i: u8 = 1,
    raster: Raster = .off,
    load_i: u8 = 0,
    hud: bool = true,
    blend: [NB_PLANES]Blend = .{ .alpha, .alpha, .alpha, .alpha }, // HW 1.22.0
    key: bool = false, // the true-colour planes' off-band pixels transparent (HW 1.22.0)
    scene: Scene = .none, // a preset's picture instead of the stripes (see sameLayout)

    /// The preset `s`: 8-bit picture, true-colour effect layer, ALPHA title; no HUD (the title is the label).
    pub fn preset(s: Scene, from: Config) Config {
        var c = Config{ .n = 3, .kinds = .{ .normal, .tc, .normal, .normal }, .hud = false, .scene = s, .load_i = from.load_i };
        c.blend[1] = switch (s) {
            .add_glow => .add,
            .sub_shadow => .sub,
            .mul_tint => .mul,
            else => .alpha,
        };
        c.key = s == .tc_key;
        return c;
    }
    /// A key keeps the preset's picture only if it leaves the planes alone (blend, key, load): the
    /// picture is drawn for this layout, so ADD -> SUB on the same glow is a comparison.
    pub fn keepsScene(c: Config, old: Config) bool {
        return c.n == old.n and c.hud == old.hud and c.redraw == old.redraw and c.raster == old.raster and
            std.mem.eql(Kind, &c.kinds, &old.kinds);
    }
    pub fn enabled(c: Config, p: usize) bool {
        return p < c.n;
    }
    pub fn band(c: Config) u16 {
        return BANDS[c.band_i];
    }
    pub fn load(c: Config) u32 {
        return LOADS[c.load_i];
    }
    /// The plane the raster drives: the lowest enabled 8-bit plane (a palette raster on a true-colour
    /// plane writes a palette it never reads), null when none.
    pub fn rasterPlane(c: Config) ?usize {
        if (c.raster == .off) return null;
        for (0..c.n) |p| if (!c.kinds[p].truecolor()) return p;
        return null;
    }
    /// Does plane p get a copper list: an overscan plane (its FLICK opens the borders) or the
    /// raster's plane in copper mode.
    pub fn hasList(c: Config, p: usize) bool {
        if (!c.enabled(p)) return false;
        const raster_here = c.rasterPlane() == p;
        if (raster_here and c.raster == .hbl) return false; // its handler flickers too
        return c.kinds[p] == .overscan or (raster_here and c.raster == .copper);
    }
    /// The planes' VRAM: ZigOS gives every plane a normal buffer at reset, a kind allocates more.
    pub fn vramBytes(c: Config) usize {
        var b: usize = NB_PLANES * NORMAL_BYTES;
        for (0..NB_PLANES) |p| {
            if (!c.enabled(p)) continue;
            b += c.kinds[p].extraBytes();
            if (c.hasList(p)) b += LIST_BYTES;
        }
        return b;
    }
    /// Does any enabled plane blend or key (the HUD then says how).
    pub fn blends(c: Config) bool {
        for (0..c.n) |p| if (c.blend[p] != .alpha) return true;
        return c.key;
    }
    pub fn fits(c: Config) bool {
        return c.vramBytes() <= VRAM_BYTES;
    }
    /// The top enabled plane (the HUD's), null with no plane.
    pub fn top(c: Config) ?usize {
        return if (c.n == 0) null else c.n - 1;
    }
};

pub fn cycle(comptime E: type, e: E, by: i8) E {
    const n: i16 = @typeInfo(E).@"enum".fields.len;
    const i: i16 = @intFromEnum(e);
    return @enumFromInt(@as(@typeInfo(E).@"enum".tag_type, @intCast(@mod(i + by, n))));
}

pub fn step(i: u8, len: usize, by: i8) u8 {
    const n: i16 = @intCast(len);
    return @intCast(@mod(@as(i16, i) + by, n));
}
