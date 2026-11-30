// --------------------------------------------------------------------------
// RACER: the VU path's real VU1 (R85 phase C, zg.vu, system table 1.31): where the capability word says a VU exists,
// the cart reads its program off its own disk (RACERVU.ZVU, tools/racer/vu_program.sh: the job server built from
// vujob.zig), opens it, and kicks each frame's job instead of serving it. One job in flight (zg.vu's rule): a frame
// first waits for the last job's answer, then rebuilds and kicks the job, draws the last answer and frees its list
// (the VU's list phase of the new job waits for that). A fault, a refused open or no answer within POLLS polls: the
// cart serves the job itself from then on (vupath.zig), the same source, so the pictures never change.
// The harness export racerVuServeAt lets apps/harness/racer_vu.mjs play the VU with the cart's own server.
// --------------------------------------------------------------------------
const std = @import("std");
const zg = @import("zigos");
const vujob = @import("vujob.zig");

pub var active: bool = false; // a VU runs our program
var kicked: u32 = 0;
var prog: []align(4096) u8 = &.{};
const FILE = "RACERVU.ZVU";
const POLLS: u32 = 2_000_000; // ~0.5 s of polls on the board before the cart takes the jobs back

/// The program's bytes this cart needs (header + footprint), or 0 when no VU is asked for or the file is absent.
pub fn need() usize {
    if (!zg.vu.present()) return 0;
    const lay = zg.disk.mount() orelse return 0;
    const e = zg.disk.find(lay, FILE) orelse return 0;
    var h: zg.vu.Header = undefined;
    if (e.len < @sizeOf(zg.vu.Header) or zg.disk.read(e, std.mem.asBytes(&h)) < @sizeOf(zg.vu.Header)) return 0;
    if (h.magic != zg.vu.MAGIC or h.image + @sizeOf(zg.vu.Header) != e.len or h.footprint < h.image) return 0;
    return std.mem.alignForward(usize, @sizeOf(zg.vu.Header) + h.footprint, 4096);
}

/// Carve `bytes` (need()), read the program into it and open it on the VU. False: the cart serves its jobs itself.
pub fn open(bytes: usize) bool {
    const raw = zg.mem.alloc(u8, bytes + 4096) orelse return false;
    const at = std.mem.alignForward(usize, @intFromPtr(raw.ptr), 4096) - @intFromPtr(raw.ptr);
    prog = @alignCast(raw[at..][0..bytes]);
    @memset(prog, 0);
    const lay = zg.disk.mount() orelse return false;
    const e = zg.disk.find(lay, FILE) orelse return false;
    if (zg.disk.read(e, prog[0..e.len]) != e.len) return false;
    active = zg.vu.open(@ptrCast(prog.ptr));
    kicked = 0;
    zg.Console.log("racer,vu,open,{},{}", .{ @intFromBool(active), bytes });
    return active;
}

/// The job kicked last is answered (true), or the VU is gone (false: the caller serves it and stops using the VU).
pub fn wait() bool {
    var n: u32 = 0;
    while (n < POLLS) : (n += 1) {
        switch (zg.vu.done(kicked)) {
            0 => continue,
            1 => return true,
            else => break, // a fault
        }
    }
    zg.Console.log("racer,vu,lost,{},{}", .{ kicked, n });
    zg.vu.close(); // reset: it must not write the job's list after the cart has served the job itself
    active = false;
    return false;
}

pub fn kick(j: *const vujob.Job) bool {
    if (!zg.vu.kick(j)) {
        active = false;
        return false;
    }
    kicked += 1;
    return true;
}

/// The lists drawn so far: every one but the job just kicked.
pub fn freeDrawn() void {
    if (kicked != 0) zg.vu.free(kicked - 1);
}

fn serveAt(a: u32) callconv(.c) void {
    vujob.serveHere(@ptrFromInt(a));
}
comptime {
    @export(&serveAt, .{ .name = "racerVuServeAt" });
}
