// FORCE RECONNECT (wifi_relink.zig) against the fake tools (wifi_fake.zig): a scan that works, then
// the card's network joined on S99wifi's files; no scan working: nothing stopped; no wifi.conf: said.
const std = @import("std");
const job = @import("wifi_job.zig");
const wk = @import("wifi_worker.zig");
const relink = @import("wifi_relink.zig");
const Fake = @import("wifi_fake.zig").Fake;

const io = std.testing.io;
var scratch: [wk.SCRATCH]u8 = undefined;
const SAVED = "network={\r\n\tssid=\"Metaverse\"\r\n\tpsk=0123\r\n}\r\n";

fn reconnect(f: *Fake) job.Result {
    const env = f.env();
    var req = job.Request{ .kind = .reconnect };
    var res: job.Result = .{};
    job.perform(&env, &req, &res, &scratch);
    return res;
}

fn saveCard(f: *Fake) !void {
    try f.tmp.dir.writeFile(io, .{ .sub_path = "card/wifi.conf", .data = SAVED });
}

fn count(f: *const Fake, prefix: []const u8) usize {
    var n: usize = 0;
    for (0..f.n) |i| n += @intFromBool(std.mem.startsWith(u8, f.call(i), prefix));
    return n;
}

fn gone(f: *Fake, name: []const u8) bool {
    var p: [64]u8 = undefined;
    _ = f.tmp.dir.statFile(io, std.fmt.bufPrint(&p, "run/{s}", .{name}) catch unreachable, .{}) catch return true;
    return false;
}

test "a failed scan, a good one, then the card's network on wpa.conf / wpa.log, DHCP, the link read" {
    const f = try Fake.init("bin");
    defer f.deinit();
    try saveCard(f);
    f.scan_busy = 2; // two scans fail (SCAN-FAILED -52), the third works
    f.link_out = "Connected to 11:22:33:44:55:77 (on wlan0)\n\tSSID: Metaverse\n";
    const res = reconnect(f);
    try std.testing.expectEqual(job.Fail.none, res.fail);
    try std.testing.expectEqualStrings("Metaverse", res.connected.?.slice());
    try std.testing.expectEqualStrings("192.168.0.16", res.ip());
    try std.testing.expectEqual(@as(usize, 3), count(f, "iw|dev|wlan0|scan"));
    // the scans come BEFORE the supplicant is stopped: a join after a scan that worked
    const order = [_][]const u8{ "iw|dev|wlan0|scan", "killall|-q|wpa_supplicant", "wpa_supplicant|-B|-i|wlan0|-c|", "udhcpc|-i|wlan0|-q|-n", "iw|dev|wlan0|link" };
    var last: usize = 0;
    for (order) |o| {
        const at = f.find(o) orelse return error.TestUnexpectedResult;
        try std.testing.expect(at >= last);
        last = at;
    }
    try std.testing.expect(f.saw("/run/wpa.conf|-f|") and f.saw("/run/wpa.log"));
    try std.testing.expect(!f.saw("osd.conf")); // the card's network, not an OSD join's
    var buf: [256]u8 = undefined;
    const conf = try f.tmp.dir.readFile(io, "run/wpa.conf", &buf);
    try std.testing.expect(std.mem.indexOfScalar(u8, conf, '\r') == null); // CRs dropped, as S99wifi
    try std.testing.expectEqual(@as(?bool, true), f.marked_stop); // the watchdog skipped its ticks meanwhile
    try std.testing.expect(gone(f, "osd.log")); // the watchdog's again
}

test "no scan works in SCAN_TRIES tries: scan_failed, the supplicant never stopped nor started" {
    const f = try Fake.init("bin");
    defer f.deinit();
    try saveCard(f);
    f.scan_busy = relink.SCAN_TRIES;
    const res = reconnect(f);
    try std.testing.expectEqual(job.Fail.scan_failed, res.fail);
    try std.testing.expectEqual(@as(usize, relink.SCAN_TRIES), count(f, "iw|dev|wlan0|scan"));
    try std.testing.expectEqual(@as(?usize, null), f.find("killall"));
    try std.testing.expectEqual(@as(?usize, null), f.find("wpa_supplicant"));
    try std.testing.expect(gone(f, "osd.log"));
}

test "no wifi.conf on the card: no_saved, nothing scanned or stopped" {
    const f = try Fake.init("bin");
    defer f.deinit();
    const res = reconnect(f);
    try std.testing.expectEqual(job.Fail.no_saved, res.fail);
    try std.testing.expectEqual(@as(?usize, null), f.find("iw|dev|wlan0|scan"));
    try std.testing.expectEqual(@as(?usize, null), f.find("killall"));
}

test "the join after the scan times out: said, and the watchdog's marker is still removed" {
    const f = try Fake.init("bin");
    defer f.deinit();
    try saveCard(f);
    f.log = "wlan0: Trying to associate\n";
    const res = reconnect(f);
    try std.testing.expectEqual(job.Fail.timeout, res.fail);
    try std.testing.expectEqual(@as(?usize, null), f.find("udhcpc|-i|wlan0|-q"));
    try std.testing.expect(gone(f, "osd.log"));
}
