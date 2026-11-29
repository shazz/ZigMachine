// The system table's version, read at compile time from sys_abi.txt's `version <major>.<minor>`
// line (fpga/tools/sys_abi.py writes that file; this only reads it), so the ROM's POST banner
// (rom/kos/banner.zig) names the table it was built for with no second copy of the number.
// A sys_abi.txt without the line is a compile error, never a default.
const std = @import("std");

const TEXT = @embedFile("sys_abi.txt");

fn field(comptime which: usize) u32 {
    @setEvalBranchQuota(200_000);
    comptime {
        var lines = std.mem.splitScalar(u8, TEXT, '\n');
        while (lines.next()) |l| {
            if (!std.mem.startsWith(u8, l, "version ")) continue;
            var parts = std.mem.splitScalar(u8, l["version ".len..], '.');
            const major = parts.next() orelse @compileError("sys_abi.txt: version has no major");
            const minor = parts.next() orelse @compileError("sys_abi.txt: version has no minor");
            const s = if (which == 0) major else minor;
            return std.fmt.parseInt(u32, std.mem.trim(u8, s, " \r"), 10) catch @compileError("sys_abi.txt: version is not <major>.<minor>");
        }
        @compileError("sys_abi.txt: no `version` line");
    }
}

pub const MAJOR: u32 = field(0);
pub const MINOR: u32 = field(1);

test "the version sys_abi.txt names" {
    try std.testing.expect(MAJOR >= 1);
    try std.testing.expect(MAJOR > 1 or MINOR >= 29);
}
