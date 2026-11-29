// --------------------------------------------------------------------------
// RACER: the VU1 path (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md; key F8, AZERTY-safe: glass passes
// F1-F10 through). The frame's geometry is a vujob.zig Job: posted after this frame's view is known and drawn
// in the NEXT frame (one frame of latency, the PS2 VU1 shape), so ZIGGY overlaps it with the game. Frame N:
// post job N, wait for job N-1, draw N-1's sky and list (POLY ranges between the breaks; a shadow / smoke
// record through the AffineSink's emitter, as polysink.zig does), then free the list: without a VU (the
// browser, the native host, KESTREL: today everywhere) ZIGGY serves job N right there, the same source the
// VU runs, so every host draws the same pixels. A paused frame repeats its view: it is the CPU path's own
// picture byte for byte. Not for the drive mode, the f32 A/B or the visibility oracle: those take the CPU path.
// The harness exports (racerVuHold / racerVuServe / racerVuJob / racerVuBreak) let fpga/tests/test_vu_frame.py snapshot the
// cart's memory between a job's post and its serve.
// --------------------------------------------------------------------------
const std = @import("std");
const zg = @import("zigos");
const bench = @import("bench.zig");
const cam = @import("cam.zig");
const poly = @import("poly.zig");
const sinks = @import("sinks.zig");
const types = @import("types.zig");
const vujob = @import("vujob.zig");
const xf = @import("xform.zig");

comptime {
    if (@sizeOf(vujob.Poly) != @sizeOf(zg.chisel_poly.Poly)) @compileError("vupath: vujob.Poly is not a POLY record");
}
const CLIP = zg.chisel_poly.Clip{ .x = 0, .y = xf.Y0, .w = 320, .h = xf.Y1 - xf.Y0 };
const MAXP = @import("frame.zig").MAXP;

pub var on: bool = false; // key F8
var hold: bool = false; // the harness: post, but leave the serve to racerVuServe
var break_breaks: bool = false; // racer_vu.mjs --break (racerVuBreak): the break records skipped, no shadow or smoke drawn
var job: *vujob.Job = undefined; // the one posted (carved on the first use)
var list: []vujob.Poly = &.{}; // the last job's answer, drawn this frame; MAXP records when the RAM allows
var breaks: []u16 = &.{};
var carved: bool = false;
var no_room: bool = false; // asked once, logged once
var pending: bool = false; // posted, not served
/// What the next frame draws from the last served job (the job itself is rebuilt before that frame's fill).
const Drawn = struct { view: cam.View, yaw: u32, n: u32, nbreaks: u32, stats: [8]u32 };
var drawn: ?Drawn = null;

const BREAKS = 1024; // shadows + smoke a frame: 8 cars x their shadow faces + 2 x 24 puffs, with room
const MARGIN = 16 << 10; // cart RAM left to what the cart may still ask for (polysink's records, a car file's stage)

/// The job, the list and the breaks, checked against the window first (a refused zg.mem.alloc counts as a bug). The list
/// takes what is left down to MARGIN, up to MAXP records: a frame past it overflows (err 3) and the path turns itself off.
fn carve() void {
    const fixed = @sizeOf(vujob.Job) + BREAKS * 2 + MARGIN;
    const free = zg.mem.free();
    const cap = if (free > fixed) @min(MAXP, (free - fixed) / @sizeOf(vujob.Poly)) else 0;
    if (cap < 1024) {
        no_room = true;
        return zg.Console.log("racer,vu,no_room,{},{}", .{ free, fixed + 1024 * @sizeOf(vujob.Poly) });
    }
    job = &zg.mem.mustAlloc(vujob.Job, 1)[0];
    breaks = zg.mem.mustAlloc(u16, BREAKS);
    list = zg.mem.mustAlloc(vujob.Poly, cap);
    carved = true;
    zg.Console.log("racer,vu,list,{}", .{cap});
}

/// Wait for the job in flight and forget the last answer: before anything rewrites what a job reads or writes (a menu
/// frame's own use of the frame, a track or car load, the path turned off). The next VU frame draws the sky only.
/// Without a VU the job was served in its frame: nothing is in flight (the harness's held job is served here).
pub fn drain() void {
    if (pending) serve(job);
    drawn = null;
}

/// Key F8: the path on or off, drained either way.
pub fn toggle() void {
    drain();
    on = !on;
}

/// The path may run: chosen, eligible this frame, and its RAM carved (on the first use; no room = the CPU path).
pub fn ready(d: anytype) bool {
    if (!on or @import("fx.zig").use_f32 or @import("oracle.zig").all_tiles) return false;
    if (d.pose == null and d.drive.mode != .off) return false;
    if (!carved and !no_room) carve();
    return carved;
}

fn build(d: anytype, j: *vujob.Job, v: *const cam.View, yaw: u32) void {
    j.* = .{ .layout = vujob.layoutHash(), .frame = addr(&d.f), .track = addr(d.cur()), .r = d.r, .decals = @intFromBool(d.decals),
        .ring = @import("frame.zig").ring, .yaw = yaw, .list = addr(list.ptr), .breaks = addr(breaks.ptr), .cap = @intCast(list.len), .bcap = BREAKS, .track_gen = @import("tilecull.zig").generation };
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

fn serve(j: *vujob.Job) void {
    if (vujob.geometry(j)) vujob.emit(j);
    pending = false;
    if (j.err != 0) { // a refused layout or an overflowed list: this frame draws what came back, then the CPU path
        zg.Console.log("racer,vu,err,{},{}", .{ j.err, j.stats[6] });
        on = false;
    }
    drawn = .{ .view = @as(*const cam.View, @ptrCast(@alignCast(&j.view))).*, .yaw = j.yaw, .n = j.n, .nbreaks = j.nbreaks, .stats = j.stats };
}

/// The frame's 3D view through the VU path: its counts for the HUD and the report (the drawn job's).
pub fn frame(d: anytype, fb: *zg.LogicalFB, v: *const cam.View, yaw: u32) bench.Counts {
    const last = drawn; // the last job's answer: its list is not touched until this frame's serve
    build(d, job, v, yaw);
    pending = true;
    var c = bench.Counts{};
    if (last) |*p| {
        d.p.sky(fb, &p.view, p.yaw);
        fill(d, fb, p);
        c = .{ .tiles = p.stats[0], .faces = p.stats[1], .verts = p.stats[5], .polys = p.n };
    } else d.p.sky(fb, v, yaw);
    if (!hold) serve(job); // the list is free: CHISEL drew the last one (fill ends with a sync)
    return c;
}

/// Job `p`'s list: POLY over each range between breaks, a break record on the CPU (it reads the plane).
fn fill(d: anytype, fb: *zg.LogicalFB, p: *const Drawn) void {
    const aff = &d.p.aff;
    aff.begin(fb);
    var e = poly.Emitter(sinks.AffineSink){ .sink = aff, .y_min = xf.Y0, .y_max = xf.Y1, .w = 320 };
    const has_poly = zg.caps.has(.chisel_poly);
    var s: usize = 0;
    for (breaks[0..p.nbreaks]) |b| {
        fire(aff, &e, list[s..b], has_poly);
        const r = &list[b];
        var xs: [types.MAXV]i16 = undefined;
        var ys: [types.MAXV]i16 = undefined;
        const n = r.n & types.COUNT;
        for (0..n) |k| {
            xs[k] = r.v[k][0];
            ys[k] = r.v[k][1];
        }
        if (break_breaks) {} else if (r.n & types.SHADOW != 0) e.shadow(xs[0..n], ys[0..n]) else e.light(xs[0..n], ys[0..n]);
        s = b + 1;
    }
    fire(aff, &e, list[s..p.n], has_poly);
    aff.flush();
    d.p.os.blitSync();
}

fn fire(aff: *sinks.AffineSink, e: anytype, recs: []const vujob.Poly, has_poly: bool) void {
    if (recs.len == 0) return;
    if (!has_poly) { // no POLY op (KESTREL): the CPU's emitter into AFFINE spans, as the default path draws
        for (recs) |*r| {
            var xs: [types.MAXV]i16 = undefined;
            var ys: [types.MAXV]i16 = undefined;
            for (0..r.n) |k| {
                xs[k] = r.v[k][0];
                ys[k] = r.v[k][1];
            }
            e.poly(xs[0..r.n], ys[0..r.n], r.colour);
        }
        return;
    }
    aff.flush(); // the AFFINE spans before these records
    const hw: [*]const zg.chisel_poly.Poly = @ptrCast(recs.ptr);
    zg.chisel_poly.fill(aff.fb, sinks.TEX, hw[0..recs.len], CLIP, .{});
    aff.fired = true; // WHY: the next shadow's sync must wait for this op
}

fn holdExport(x: u32) callconv(.c) void {
    hold = x != 0;
}
fn breakExport(x: u32) callconv(.c) void {
    break_breaks = x != 0;
}
fn serveExport() callconv(.c) u32 {
    if (!pending) return 0;
    serve(job);
    return 1;
}
fn jobExport() callconv(.c) u32 {
    return if (pending) addr(job) else 0;
}
comptime {
    @export(&holdExport, .{ .name = "racerVuHold" });
    @export(&breakExport, .{ .name = "racerVuBreak" });
    @export(&serveExport, .{ .name = "racerVuServe" });
    @export(&jobExport, .{ .name = "racerVuJob" });
}
