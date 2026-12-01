// --------------------------------------------------------------------------
// RACER: the module globals a VU1 job carries (vujob.zig, R85 phase C). The VU's program is its own compilation, with
// its own copy of every global; the job carries the cart's, byte for byte, through this one list both builds share.
// A global the geometry reads and this list misses would be the VU's default: fpga/tests/test_vu_frame.py's knobs
// frame and its globals mutant catch that. No ZigOS import.
// --------------------------------------------------------------------------
const std = @import("std");
const carlod = @import("carlod.zig");
const carmodel = @import("carmodel.zig");
const carview = @import("carview.zig");
const clip = @import("clip.zig");
const haze = @import("haze.zig");
const hide = @import("hide.zig");
const project = @import("project.zig");
const smoke = @import("smoke.zig");

/// The module globals the geometry reads, copied from the cart into the Job and from the Job into the VU's own.
const GLOBALS = .{
    &clip.near,                        &clip.break_canonical,              &clip.break_drop,
    &project.shade,                    &project.headroom,                  &@import("pvs.zig").break_thin,
    &hide.mask,                        &@import("carcull.zig").break_cull, &@import("tilecull.zig").break_cull,
    &@import("under.zig").break_under, &@import("ground.zig").break_decks, &@import("wheelspin.zig").break_still,
    &carlod.far_level,                 &carlod.still_far,                  &carlod.no_far_shadow,
    &haze.active,                      &haze.lut,                          &haze.band_of,
    &smoke.hidden,                     &carmodel.active,                   &carview.posed_vs,
    &carview.posed_fs,
};

pub const BYTES: usize = blk: {
    var n: usize = 0;
    for (GLOBALS) |g| n += std.mem.alignForward(usize, @sizeOf(@TypeOf(g.*)), 4);
    break :blk n;
};

/// The live globals into `buf`.
pub fn save(buf: *[BYTES]u8) void {
    var at: usize = 0;
    inline for (GLOBALS) |g| {
        const n = @sizeOf(@TypeOf(g.*));
        @memcpy(buf[at..][0..n], std.mem.asBytes(g));
        at += std.mem.alignForward(usize, n, 4);
    }
}

/// `buf` into the live globals.
pub fn load(buf: *const [BYTES]u8) void {
    var at: usize = 0;
    inline for (GLOBALS) |g| {
        const n = @sizeOf(@TypeOf(g.*));
        @memcpy(std.mem.asBytes(g), buf[at..][0..n]);
        at += std.mem.alignForward(usize, n, 4);
    }
}
