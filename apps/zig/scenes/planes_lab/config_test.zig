// PLANES LAB: the VRAM bill, the keys and the pattern, natively (build.sh NATIVE_TESTS).
const std = @import("std");
const cfg = @import("config.zig");
const menu = @import("menu.zig");
const pat = @import("pattern.zig");
const t = std.testing;

test "the default fits: one normal plane, nothing but the reset's four buffers" {
    const c = cfg.Config{};
    try t.expectEqual(@as(usize, 4 * 64_000), c.vramBytes());
    try t.expect(c.fits());
}

test "four true-colour full planes do not fit, nor three and an overscan (its list), three and a normal do" {
    var c = cfg.Config{ .n = 4, .kinds = .{ .tc_full, .tc_full, .tc_full, .tc_full } };
    try t.expect(!c.fits()); // 256,000 + 4 x 224,000 > 1 MiB
    c.kinds[3] = .overscan;
    try t.expectEqual(@as(usize, 4 * 64_000 + 3 * 224_000 + 112_000 + cfg.LIST_BYTES), c.vramBytes());
    try t.expect(!c.fits()); // the FLICK list is the 11 KB too many
    c.kinds[3] = .normal;
    try t.expect(c.fits());
}

test "a disabled plane costs no more than its reset buffer" {
    const c = cfg.Config{ .n = 1, .kinds = .{ .normal, .tc_full, .tc_full, .tc_full } };
    try t.expectEqual(@as(usize, 4 * 64_000), c.vramBytes());
}

test "the raster goes to the lowest enabled 8-bit plane, none when all are true colour" {
    var c = cfg.Config{ .n = 3, .kinds = .{ .tc, .overscan, .normal, .normal }, .raster = .copper };
    try t.expectEqual(@as(?usize, 1), c.rasterPlane());
    try t.expect(c.hasList(1)); // overscan + copper raster: one list
    c.raster = .hbl;
    try t.expect(!c.hasList(1)); // its handler flickers: no list
    c.kinds[1] = .tc;
    c.kinds[2] = .tc_full;
    try t.expectEqual(@as(?usize, null), c.rasterPlane());
    c.raster = .off;
    try t.expectEqual(@as(?usize, null), (cfg.Config{ .n = 4 }).rasterPlane());
}

test "keys: digits, letters, unknown keys refused" {
    const c = cfg.Config{};
    try t.expectEqual(@as(u8, 3), menu.key(c, '3').?.n);
    try t.expectEqual(@as(u8, 0), menu.key(c, '0').?.n);
    try t.expectEqual(cfg.Kind.overscan, menu.key(c, 'o').?.kinds[2]);
    try t.expectEqual(cfg.Redraw.full, menu.key(c, 'd').?.redraw);
    try t.expectEqual(@as(?cfg.Config, null), menu.key(c, 'a')); // a / q / w / z / m move on AZERTY
    try t.expectEqual(@as(?cfg.Config, null), menu.key(c, '/'));
}

test "the arrows: Left / Right wrap the planes, the load clamps at both ends" {
    const c = cfg.Config{ .n = 0 };
    try t.expectEqual(@as(u8, 4), menu.change(c, .planes, -1).n);
    try t.expectEqual(@as(u8, 0), menu.change(c, .load, -1).load_i);
    const top = cfg.Config{ .load_i = cfg.LOADS.len - 1 };
    try t.expectEqual(top.load_i, menu.change(top, .load, 1).load_i);
    try t.expectEqual(menu.Field.key, menu.move(.planes, 0));
}

test "the blend keys cycle one plane's mode, k the key, and only then does the HUD say so" {
    const c = cfg.Config{ .n = 4 };
    try t.expect(!c.blends());
    const a = menu.key(c, 't').?;
    try t.expectEqual(cfg.Blend.add, a.blend[1]);
    try t.expectEqual(cfg.Blend.alpha, a.blend[0]);
    try t.expectEqual(cfg.Blend.alpha, menu.key(menu.key(menu.key(a, 't').?, 't').?, 't').?.blend[1]); // wraps
    try t.expect(a.blends() and menu.key(c, 'k').?.key and menu.key(c, 'k').?.blends());
    try t.expect(!(cfg.Config{ .n = 1, .blend = .{ .alpha, .mul, .alpha, .alpha } }).blends()); // plane 1 is off
}

test "the keyed true-colour table draws the off-band pixels in the key, the band unchanged" {
    var plain: [pat.PERIOD * pat.W]u16 = undefined;
    var keyed: [pat.PERIOD * pat.W]u16 = undefined;
    pat.fill16(2, &plain, null);
    pat.fill16(2, &keyed, cfg.TC_KEY);
    for (plain, keyed, 0..) |a, b, i| {
        const own = pat.index(2, i / pat.W, i % pat.W) != 0;
        try t.expectEqual(if (own) a else cfg.TC_KEY, b);
        try t.expect(a != cfg.TC_KEY); // the key never occurs unkeyed: an unkeyed plane stays whole
    }
}

test "the pattern: each plane owns one band of four, the gaps transparent" {
    var owned = [_]usize{0} ** 4;
    for (0..64) |x| for (0..4) |p| {
        if (pat.index(p, 0, x) != 0) owned[p] += 1;
    };
    try t.expectEqual([_]usize{ 16, 16, 16, 16 }, owned);
    try t.expectEqual(pat.index(1, 5, 20), pat.index(1, 0, 25)); // a row down = a pixel right
}

test "the raster bar bounces inside the 280 lines" {
    try t.expectEqual(@as(usize, 0), pat.barTop(0));
    try t.expectEqual(@as(usize, 248), pat.barTop(124));
    try t.expectEqual(@as(usize, 246), pat.barTop(125));
    try t.expectEqual(pat.PAPER, pat.rasterColour(10, 100));
    try t.expect(pat.rasterColour(115, 100).r > 0);
}
