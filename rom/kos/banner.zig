// --------------------------------------------------------------------------
// KOS's POST banner: the ROM's name, the system table it was built for and, where the host measured
// one, the CPU clock: "KOS 1.0 - SYS 1.29 - 111.1 MHZ" (Matt, 29 Nov). No ZigOS import (banner_test.zig).
//
// The table version is the build's (fpga/cycles/sys_abi_version.zig reads sys_abi.txt, the one
// file sys_abi.py writes). The clock comes from the host with the POST's frame count (kos.zig
// kosPostStart: bits 16-31 = MHz x 10): the board firmware passes the sys clock it measures at
// boot (fpga/cycles/bboard.c board_clock_boot, the clock glass and hostMicros use); the browser
// and the native host measure none, pass 0, and the banner is "KOS 1.0 - SYS 1.29", the same
// bytes on every run (the KOS pins). The POST's text does not clip (machine/boot.zig text: a
// line past the screen's edge wraps), so a banner wider than the columns left of it drops the
// " - " separators for single spaces, and past that the clock.
// --------------------------------------------------------------------------
const std = @import("std");

pub const MAX = 40;

/// The banner for `name` ("KOS 1.0", "TOS 5.0") in at most `cols` columns; `mhz10` 0 = no clock.
pub fn format(buf: *[MAX]u8, name: []const u8, major: u32, minor: u32, mhz10: u32, cols: usize) []const u8 {
    const limit = @min(cols, MAX);
    if (mhz10 != 0) {
        if (fits(buf, limit, "{s} - SYS {d}.{d} - {d}.{d} MHZ", .{ name, major, minor, mhz10 / 10, mhz10 % 10 })) |s| return s;
        if (fits(buf, limit, "{s} SYS {d}.{d} {d}.{d} MHZ", .{ name, major, minor, mhz10 / 10, mhz10 % 10 })) |s| return s;
    }
    if (fits(buf, limit, "{s} - SYS {d}.{d}", .{ name, major, minor })) |s| return s;
    return name[0..@min(name.len, limit)];
}

fn fits(buf: *[MAX]u8, limit: usize, comptime f: []const u8, args: anytype) ?[]const u8 {
    const s = std.fmt.bufPrint(buf, f, args) catch return null;
    return if (s.len <= limit) s else null;
}

/// kosPostStart's argument: the frame count (bits 0-15), the host's clock in MHz x 10 (16-31).
pub fn frames(arg: u32) u32 {
    return arg & 0xFFFF;
}
pub fn clock(arg: u32) u32 {
    return arg >> 16;
}
