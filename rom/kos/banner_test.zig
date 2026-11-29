// KOS's POST banner (banner.zig), natively (build.sh NATIVE_TESTS).
const std = @import("std");
const banner = @import("banner.zig");
const t = std.testing;

test "the board: name, table and clock, with the separators when they fit" {
    var b: [banner.MAX]u8 = undefined;
    try t.expectEqualStrings("TOS 5.0 - SYS 1.29 - 111.1 MHZ", banner.format(&b, "TOS 5.0", 1, 29, 1111, 40));
    try t.expectEqualStrings("KOS 1.0 - SYS 1.29 - 100.0 MHZ", banner.format(&b, "KOS 1.0", 1, 29, 1000, 40));
}

test "the POST's columns: KOS 27 (x 104), TOS 26 (x 112): single spaces, never past the edge" {
    var b: [banner.MAX]u8 = undefined;
    try t.expectEqualStrings("KOS 1.0 SYS 1.29 111.1 MHZ", banner.format(&b, "KOS 1.0", 1, 29, 1111, 27));
    try t.expectEqualStrings("TOS 5.0 SYS 1.29 111.1 MHZ", banner.format(&b, "TOS 5.0", 1, 29, 1111, 26));
    try t.expectEqualStrings("KOS 1.0 - SYS 1.29", banner.format(&b, "KOS 1.0", 1, 29, 1111, 20)); // no room for the clock
    try t.expectEqualStrings("KOS", banner.format(&b, "KOS 1.0", 1, 29, 0, 3));
}

test "no clock measured (the browser, the native host): the table only, the same bytes every run" {
    var b: [banner.MAX]u8 = undefined;
    try t.expectEqualStrings("KOS 1.0 - SYS 1.29", banner.format(&b, "KOS 1.0", 1, 29, 0, 27));
    try t.expectEqualStrings("KOS 1.0 - SYS 2.0", banner.format(&b, "KOS 1.0", 2, 0, 0, 27));
}

test "kosPostStart's argument: frames in the low half, the clock in the high half" {
    try t.expectEqual(@as(u32, 180), banner.frames(180));
    try t.expectEqual(@as(u32, 0), banner.clock(180));
    const arg: u32 = 1111 << 16 | 180;
    try t.expectEqual(@as(u32, 180), banner.frames(arg));
    try t.expectEqual(@as(u32, 1111), banner.clock(arg));
}
