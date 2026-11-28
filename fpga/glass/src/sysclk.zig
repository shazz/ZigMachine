// The sys clock the cart's firmware measured at boot (map_cart.zig SYSCLK, cycles/bclock.h; R85): what
// turns the cycles glass shows (the frame budget, the music's load) into shares of real time. One glass
// binary runs on KESTREL (100 MHz) and PEREGRINE (a faster sys), so the clock is read, never assumed.
// A firmware built before R85 writes no word: its board ran 100 MHz, and so does what it reports.
const std = @import("std");
const mc = @import("map_cart.zig");
const bus = @import("bus.zig");

pub const KESTREL_N: u32 = 10; // 1000 / 10 MHz
const N_MASK: u32 = 0xFF;

/// The N of sys = 1000/N MHz in the word, KESTREL's for an untagged or zero one.
pub fn decode(word: u32) u32 {
    if (word & mc.SYSCLK_TAG_MASK != mc.SYSCLK_TAG) return KESTREL_N;
    const n = word & N_MASK;
    return if (n == 0) KESTREL_N else n;
}

pub fn read(ddr: bus.Ddr) u32 {
    if (ddr.bytes() < mc.SYSCLK_FROM_TOP) return KESTREL_N; // a test's one-page window
    return decode(ddr.words[(ddr.bytes() - mc.SYSCLK_FROM_TOP) / 4]);
}

pub fn hz(n: u32) u32 {
    return mc.SYSCLK_VCO_KHZ * 1000 / n;
}

/// Sys cycles in a 60 Hz frame (1,666,667 at 100 MHz).
pub fn frame60(n: u32) u32 {
    return (hz(n) + 30) / 60;
}

test "the word names the divider, and an old firmware's nothing is KESTREL's 100 MHz" {
    try std.testing.expectEqual(@as(u32, 9), decode(mc.SYSCLK_TAG | 9));
    try std.testing.expectEqual(KESTREL_N, decode(0));
    try std.testing.expectEqual(KESTREL_N, decode(9)); // untagged
    try std.testing.expectEqual(KESTREL_N, decode(mc.SYSCLK_TAG));
    try std.testing.expectEqual(@as(u32, 1_666_667), frame60(KESTREL_N));
    try std.testing.expectEqual(@as(u32, 1_851_852), frame60(9));
    try std.testing.expectEqual(@as(u32, 125_000_000), hz(8));
}

test "read finds the word at the window's end" {
    var backing = [_]u32{0} ** 1024;
    const ddr = bus.Ddr{ .words = &backing };
    try std.testing.expectEqual(KESTREL_N, read(ddr));
    backing[(4096 - mc.SYSCLK_FROM_TOP) / 4] = mc.SYSCLK_TAG | 8;
    try std.testing.expectEqual(@as(u32, 8), read(ddr));
}
