// --------------------------------------------------------------------------
// PLANES LAB: the keys, as changes to a Config. No ZigOS import (config_test.zig).
//
// The arrows (and a joystick) are the menu: Up / Down pick a field, Left / Right change it. Letters
// do the same straight away; they are the ones at the same place on QWERTY and AZERTY (glass sends
// US-QWERTY key positions, so a, q, w, z, m and punctuation differ):
//   0-4 (or n)  enabled planes        u i o p  plane 0 / 1 / 2 / 3's kind (NORM OVER TC TCF)
//   d  redraw STATIC / FULL / BAND    b  the band's lines (8 16 32 64 100)
//   r  raster OFF / COPPER / HBL      c / x  CPU load up / down      h  the HUD on / off
//   e t y j  plane 0 / 1 / 2 / 3's blend mode (ALPHA ADD SUB MUL, HW 1.22.0)
//   F1 F2 F3 F4  the presets ADD GLOW / SUB SHADOW / MUL TINT / TC KEY; l  the next preset (a host
//   without F keys); then e t y j / k change the blend, the picture stays (any other key leaves it)
//   k  the true-colour key on / off   g  the defaults        Escape  back to the menu
// --------------------------------------------------------------------------
const cfg = @import("config.zig");
const Config = cfg.Config;

const K_F1: u32 = 0xE001; // the hosts' F1..F10 = 0xE001..0xE00A
const K_F4: u32 = 0xE004;

pub const Field = enum(u4) { planes, kind0, kind1, kind2, kind3, redraw, band, raster, load, hud, blend0, blend1, blend2, blend3, key };
pub const FIELDS = @typeInfo(Field).@"enum".fields.len;

pub fn label(f: Field) []const u8 {
    return switch (f) {
        .planes => "PLANES",
        .kind0 => "P0 KIND",
        .kind1 => "P1 KIND",
        .kind2 => "P2 KIND",
        .kind3 => "P3 KIND",
        .redraw => "REDRAW",
        .band => "BAND",
        .raster => "RASTER",
        .load => "CPU LOAD",
        .hud => "HUD",
        .blend0 => "P0 BLEND",
        .blend1 => "P1 BLEND",
        .blend2 => "P2 BLEND",
        .blend3 => "P3 BLEND",
        .key => "TC KEY",
    };
}

/// `c` with field `f` moved by `by` (+1 / -1).
pub fn change(c: Config, f: Field, by: i8) Config {
    var o = c;
    switch (f) {
        .planes => o.n = cfg.step(c.n, cfg.NB_PLANES + 1, by),
        .kind0, .kind1, .kind2, .kind3 => {
            const p = @intFromEnum(f) - @intFromEnum(Field.kind0);
            o.kinds[p] = cfg.cycle(cfg.Kind, c.kinds[p], by);
        },
        .redraw => o.redraw = cfg.cycle(cfg.Redraw, c.redraw, by),
        .band => o.band_i = cfg.step(c.band_i, cfg.BANDS.len, by),
        .raster => o.raster = cfg.cycle(cfg.Raster, c.raster, by),
        .load => o.load_i = @intCast(@max(0, @min(@as(i16, cfg.LOADS.len - 1), @as(i16, c.load_i) + by))),
        .hud => o.hud = !c.hud,
        .blend0, .blend1, .blend2, .blend3 => {
            const p = @intFromEnum(f) - @intFromEnum(Field.blend0);
            o.blend[p] = cfg.cycle(cfg.Blend, c.blend[p], by);
        },
        .key => o.key = !c.key,
    }
    return o;
}

/// A letter or digit key's new configuration, null when the key is not one of ours.
pub fn key(c: Config, cp: u32) ?Config {
    var o = c;
    switch (cp) {
        K_F1...K_F4 => return Config.preset(@enumFromInt(1 + cp - K_F1), c),
        'l', 'L' => return Config.preset(@enumFromInt(1 + @intFromEnum(c.scene) % 4), c),
        '0'...'4' => o.n = @intCast(cp - '0'),
        'n', 'N' => return change(c, .planes, 1),
        'u', 'U' => return change(c, .kind0, 1),
        'i', 'I' => return change(c, .kind1, 1),
        'o', 'O' => return change(c, .kind2, 1),
        'p', 'P' => return change(c, .kind3, 1),
        'd', 'D' => return change(c, .redraw, 1),
        'b', 'B' => return change(c, .band, 1),
        'r', 'R' => return change(c, .raster, 1),
        'c', 'C' => return change(c, .load, 1),
        'x', 'X' => return change(c, .load, -1),
        'h', 'H' => return change(c, .hud, 1),
        'e', 'E' => return change(c, .blend0, 1),
        't', 'T' => return change(c, .blend1, 1),
        'y', 'Y' => return change(c, .blend2, 1),
        'j', 'J' => return change(c, .blend3, 1),
        'k', 'K' => return change(c, .key, 1),
        'g', 'G' => o = .{},
        else => return null,
    }
    return o;
}

/// The menu cursor after an arrow (0 up, 1 down), wrapping.
pub fn move(f: Field, dir: u8) Field {
    return @enumFromInt(cfg.step(@intFromEnum(f), FIELDS, if (dir == 0) -1 else 1));
}
