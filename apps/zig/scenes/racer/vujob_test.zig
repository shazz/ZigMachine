// RACER: the VU1 job (vujob.zig, R85 phase C) on the host: the layout hash is stable, the globals travel in the job
// (captured, changed, and left alone by a refused job), and a job of another magic or layout is refused before it
// touches anything. The job holds 32-bit addresses (the cart's and the VU's), so its whole-frame run is not a host
// test: apps/harness/racer_vu.mjs (the cart serving it) and fpga/tests/test_vu_frame.py (the VU core vs the cart).
// `zig test apps/zig/racer_tests.zig`.
const std = @import("std");
const clip = @import("clip.zig");
const vujob = @import("vujob.zig");

test "a job of another magic or layout is refused before it touches the globals" {
    const h = vujob.layoutHash();
    try std.testing.expectEqual(h, vujob.layoutHash());
    var j: vujob.Job = .{};
    const saved = clip.near;
    defer clip.near = saved;
    clip.near = clip.NEAR_COCKPIT;
    vujob.capture(&j);
    clip.near = clip.NEAR;
    j.layout = h;
    j.magic = 0;
    try std.testing.expect(!vujob.geometry(&j));
    try std.testing.expectEqual(@as(u32, 1), j.err);
    try std.testing.expectEqual(clip.NEAR, clip.near);
    j.magic = vujob.MAGIC;
    j.layout = h +% 1;
    try std.testing.expect(!vujob.geometry(&j));
    try std.testing.expectEqual(@as(u32, 2), j.err);
    try std.testing.expectEqual(clip.NEAR, clip.near);
}
