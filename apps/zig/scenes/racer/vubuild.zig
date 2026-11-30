// --------------------------------------------------------------------------
// RACER: a VU1 job filled from the frame (vupath.zig, R85 phase C): what vujob.geometry needs, snapshotted at the post
// (the game ticks on while the VU works). No other state.
// --------------------------------------------------------------------------
const std = @import("std");
const cam = @import("cam.zig");
const vujob = @import("vujob.zig");

/// Job `j` filled for this frame's view `v`: the frame and track, the cars' and smoke's snapshots, the globals.
pub fn build(d: anytype, j: *vujob.Job, v: *const cam.View, yaw: u32, list: []vujob.Poly, breaks: []u16) void {
    j.* = .{ .layout = vujob.layoutHash(), .frame = addr(&d.f), .track = addr(d.cur()), .r = d.r, .decals = @intFromBool(d.decals),
        .ring = @import("frame.zig").ring, .yaw = yaw, .list = addr(list.ptr), .breaks = addr(breaks.ptr), .cap = @intCast(list.len), .bcap = @intCast(breaks.len), .track_gen = @import("tilecull.zig").generation };
    @memcpy(j.view[0..@sizeOf(cam.View)], std.mem.asBytes(v));
    const cars = d.pose == null and d.game.mode != .off and !@import("hide.zig").on(@import("hide.zig").CARS);
    if (cars) {
        const n = d.game.s.race.cars.len;
        j.cars = 1;
        j.ncars = @intCast(n);
        j.skip0 = @intFromBool(d.game.pov == .cockpit);
        j.car_cache = addr(&d.caches[0]);
        j.smoke_cache = addr(&d.caches[1]);
        for (0..n) |k| {
            const s = d.game.shown(k);
            const u = d.game.s.race.cars[k].old;
            @memcpy(j.snaps[k][0..@sizeOf(@TypeOf(s))], std.mem.asBytes(&s));
            @memcpy(j.under[k][0..@sizeOf(@TypeOf(u))], std.mem.asBytes(&u));
        }
        @memcpy(j.smoke[0..@sizeOf(@TypeOf(d.game.smoke))], std.mem.asBytes(&d.game.smoke));
    }
    vujob.capture(j);
}

fn addr(p: anytype) u32 {
    return @intCast(@intFromPtr(p));
}
