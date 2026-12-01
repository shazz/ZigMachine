// zg.blend: FRESCO's blend modes and the true-colour key (HW 1.22.0, capability fresco_blend; docs/hardware/HW_API.md
// "Blend modes"). How a plane's layer mixes over the planes below it, per channel, with P its premultiplied colour
// and D the picture under it: ALPHA (the default, source-over), ADD min(255, D + P), SUB max(0, D - P),
// MUL D (256 - a + P) >> 8 (modulate: white leaves D). A true-colour plane's pixels equal to the key colour can be
// transparent (its key bit). LogicalFB.setBlendMode / setTruecolorKey, ZigOS.setTruecolorKeyColour write them;
// a machine without fresco_blend mixes ALPHA and keys nothing, so ask zg.caps.has(.fresco_blend) for a fallback.
const hw = @import("hardware");

pub const Mode = enum(u2) {
    alpha = hw.BLEND_ALPHA,
    add = hw.BLEND_ADD,
    sub = hw.BLEND_SUB,
    mul = hw.BLEND_MUL,

    pub fn name(m: Mode) []const u8 {
        return switch (m) {
            .alpha => "ALPHA",
            .add => "ADD",
            .sub => "SUB",
            .mul => "MUL",
        };
    }
};

/// REG_BLEND with plane p's mode set (its key bit kept).
pub fn withMode(word: u16, p: u2, m: Mode) u16 {
    const sh: u4 = @as(u4, p) * 4;
    return (word & ~(@as(u16, 3) << sh)) | (@as(u16, @intFromEnum(m)) << sh);
}

/// REG_BLEND with plane p's key bit set or cleared (its mode kept).
pub fn withKey(word: u16, p: u2, on: bool) u16 {
    const bit = @as(u16, hw.BLEND_KEY) << (@as(u4, p) * 4);
    return if (on) word | bit else word & ~bit;
}

pub fn modeOf(word: u16, p: u2) Mode {
    return @enumFromInt(@as(u2, @truncate(word >> (@as(u4, p) * 4))));
}

const std = @import("std");

test "a plane's mode and key bits move only that plane's nibble" {
    var w: u16 = 0xFFFF;
    w = withMode(w, 2, .sub);
    try std.testing.expectEqual(@as(u16, 0xFEFF), w);
    try std.testing.expectEqual(Mode.sub, modeOf(w, 2));
    w = withKey(w, 2, false);
    try std.testing.expectEqual(@as(u16, 0xFAFF), w);
    try std.testing.expectEqual(Mode.sub, modeOf(w, 2));
    try std.testing.expectEqual(@as(u16, 0x0004), withKey(0, 0, true));
    try std.testing.expectEqual(@as(u16, 0x3000), withMode(0, 3, .mul));
}
