// --------------------------------------------------------------------------
// RACER: the VU1 geometry job (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md). ONE source, two
// compilations: the cart's wasm (ZIGGY fills a Job and, without a VU, serves it itself: vupath.zig) and
// the VU's rv32 program (apps/zig/racer_vu_job.zig), which runs it on the cart's own memory (the VU
// sees the cart's memory at the cart's offsets, so every pointer inside Frame / Track / the cars is
// valid unchanged). What a frame's geometry needs travels in the Job: the view, the draw distance, a
// snapshot of the cars and the smoke (the game ticks on while the VU works), and the GLOBALS below
// copied byte for byte (the VU's program has its own copies of every module global). The answer: the
// frame's polygons sorted far to near as CHISEL POLY records, shadows and smoke flagged (n | 0x80:
// POLY draws nothing for them) and listed in `breaks` for the CPU's darken / lighten.
// `layout` guards the two compilations: a hash of every shared struct's size and field offsets.
// No ZigOS import.
// --------------------------------------------------------------------------
const std = @import("std");
const cam = @import("cam.zig");
const carlod = @import("carlod.zig");
const carmodel = @import("carmodel.zig");
const carview = @import("carview.zig");
const clip = @import("clip.zig");
const frame = @import("frame.zig");
const haze = @import("haze.zig");
const hide = @import("hide.zig");
const project = @import("project.zig");
const smoke = @import("smoke.zig");
const trk = @import("trk.zig");
const types = @import("types.zig");
const xf = @import("xform.zig");
const vubands = @import("vubands.zig");

pub const MAGIC: u32 = 0x4D5A5655; // "UVZM"
pub const NCARS = 16;
/// A record POLY must not draw: a shadow (n | types.SHADOW) or a smoke puff (n | types.LIGHT), n > 9 for POLY; its index is
/// in `breaks`, and the CPU darkens / lightens it (vupath.zig).
pub const BREAK: u8 = types.SHADOW | types.LIGHT;

/// A CHISEL POLY record (HW 1.21.0, machine/blitter_poly.zig: 40 bytes); vupath.zig checks it against zg.chisel_poly.Poly.
pub const Poly = extern struct { n: u8, colour: u8, pad: u16 = 0, v: [types.MAXV][2]i16 };

/// The module globals the geometry reads, copied from the cart into the Job and from the Job into the VU's own.
const GLOBALS = .{
    &clip.near,              &clip.break_canonical,               &clip.break_drop,
    &project.shade,          &project.headroom,                   &@import("pvs.zig").break_thin,
    &hide.mask,              &@import("carcull.zig").break_cull,  &@import("tilecull.zig").break_cull,
    &@import("under.zig").break_under, &@import("ground.zig").break_decks, &@import("wheelspin.zig").break_still,
    &carlod.far_level,       &carlod.still_far,                   &carlod.no_far_shadow,
    &haze.active,            &haze.lut,                           &haze.band_of,
    &smoke.hidden,           &carmodel.active,                    &carview.posed_vs,
    &carview.posed_fs,
};

pub const KNOB_BYTES: usize = blk: {
    var n: usize = 0;
    for (GLOBALS) |g| n += std.mem.alignForward(usize, @sizeOf(@TypeOf(g.*)), 4);
    break :blk n;
};

fn Bytes(comptime T: type) type {
    return [std.mem.alignForward(usize, @sizeOf(T), 4)]u8;
}

pub const Job = extern struct {
    magic: u32 = MAGIC,
    layout: u32 = 0, // layoutHash() of the side that filled it
    err: u32 = 0, // the server's: 0 ok, 1 bad magic, 2 layout mismatch, 3 the list overflowed (its first records only)
    cycles: u32 = 0, // the server's clock across the job (0 where it has none)
    frame: u32 = 0, // *frame.Frame
    track: u32 = 0, // *const trk.Track
    r: u32 = 0,
    decals: u32 = 0,
    ring: u32 = 0,
    cars: u32 = 0, // 1: the race's cars and smoke (present.addCars)
    ncars: u32 = 0,
    skip0: u32 = 0, // the cockpit: the player's car not drawn
    car_cache: u32 = 0, // *xf.Cache
    smoke_cache: u32 = 0,
    list: u32 = 0, // *[cap]Poly, the answer
    breaks: u32 = 0, // *[cap]u16
    cap: u32 = 0, // records the list holds
    bcap: u32 = 0, // breaks the break list holds
    n: u32 = 0, // records written
    nbreaks: u32 = 0,
    yaw: u32 = 0, // the camera's, for the sky drawn with this list
    bands: u32 = 0, // *[cap]u16 or 0: each record's band mask (bit b: it covers a row of rows [b * band_rows, +band_rows))
    band_rows: u32 = 25, // R103's band cores: 8 bands of 320 x 25 (16 bits: up to 16 bands)
    stats: [8]u32 = @splat(0), // the frame's types.Stats
    view: Bytes(cam.View) align(4) = undefined,
    snaps: [NCARS]Bytes(carview.Snap) align(4) = undefined,
    under: [NCARS]Bytes(?u16) align(4) = undefined,
    smoke: Bytes(smoke.Smoke) align(4) = undefined,
    knobs: [KNOB_BYTES]u8 align(4) = undefined,
};

/// Sizes and field offsets of every struct both compilations share: equal hashes = the same layout.
pub fn layoutHash() u32 {
    @setEvalBranchQuota(20000);
    var h = std.hash.Fnv1a_32.init();
    inline for (.{ Job, frame.Frame, trk.Track, trk.Face, xf.Entry, xf.Cache, types.Rec, types.Stats, cam.View, carview.Snap, carmodel.Set, smoke.Smoke, Poly }) |T| {
        h.update(std.mem.asBytes(&@as(u32, @sizeOf(T))));
        inline for (std.meta.fields(T)) |f| h.update(std.mem.asBytes(&@as(u32, @offsetOf(T, f.name))));
    }
    return h.final();
}

/// The globals into the job (the cart, at post time).
pub fn capture(j: *Job) void {
    var at: usize = 0;
    inline for (GLOBALS) |g| {
        const n = @sizeOf(@TypeOf(g.*));
        @memcpy(j.knobs[at..][0..n], std.mem.asBytes(g));
        at += std.mem.alignForward(usize, n, 4);
    }
}

/// fpga/tests/test_vu_frame.py's mutant (ZM_RTL_BREAK=1: the VU program's root declares `vu_break_globals`): the job's
/// globals never reach the VU's own copies, which keep their defaults.
const break_globals = @hasDecl(@import("root"), "vu_break_globals") and @import("root").vu_break_globals;

fn apply(j: *const Job) void {
    if (comptime break_globals) return;
    var at: usize = 0;
    inline for (GLOBALS) |g| {
        const n = @sizeOf(@TypeOf(g.*));
        @memcpy(std.mem.asBytes(g), j.knobs[at..][0..n]);
        at += std.mem.alignForward(usize, n, 4);
    }
}

fn ptr(comptime T: type, a: u32) T {
    return @ptrFromInt(a);
}

fn viewOf(j: *Job) *const cam.View {
    return @ptrCast(@alignCast(&j.view));
}

/// Phase 1: visibility, collect, the far ring, the smoke and the cars, the sort (view.zig + present.addCars's order).
pub fn geometry(j: *Job) bool {
    if (j.magic != MAGIC) return fail(j, 1);
    if (j.layout != layoutHash()) return fail(j, 2);
    apply(j);
    const f = ptr(*frame.Frame, j.frame);
    const t = ptr(*const trk.Track, j.track);
    const v = viewOf(j);
    f.visibility(t, v, j.r);
    f.collect(t, v, j.decals != 0);
    f.far(t, v, j.r, j.ring);
    if (j.cars != 0) {
        const s: *smoke.Smoke = @ptrCast(@alignCast(&j.smoke));
        s.draw(f, ptr(*xf.Cache, j.smoke_cache), v);
        const snaps: [*]const carview.Snap = @ptrCast(@alignCast(&j.snaps));
        const under: [*]const ?u16 = @ptrCast(@alignCast(&j.under));
        carview.drawRace(f, ptr(*xf.Cache, j.car_cache), v, t, snaps[0..j.ncars], under[0..j.ncars], j.skip0 != 0, j.r);
    }
    f.sort();
    return true;
}

fn fail(j: *Job, e: u32) bool {
    j.err = e;
    j.n = 0;
    j.nbreaks = 0;
    return false;
}

/// Phase 2 (once the list is free: CHISEL has drawn the last one): the sorted polygons as POLY records + breaks.
pub fn emit(j: *Job) void {
    const f = ptr(*frame.Frame, j.frame);
    const list = ptr([*]Poly, j.list);
    const breaks = ptr([*]u16, j.breaks);
    const s = f.stats;
    j.stats = .{ s.tiles, s.faces, s.back, s.rejected, s.clipped, s.verts, s.polys, s.dropped };
    var n: u32 = 0;
    var nb: u32 = 0;
    const rcp = vubands.recip(@max(j.band_rows, 1));
    for (f.order[0..s.polys]) |i| {
        if (n == j.cap or nb == j.bcap) {
            j.err = 3;
            break;
        }
        const r = &f.kept[i];
        const c = r.n & types.COUNT;
        const o = &list[n];
        o.* = .{ .n = c, .colour = r.c, .v = undefined };
        for (0..types.MAXV) |k| o.v[k] = if (k < c) .{ r.x[k], r.y[k] } else .{ 0, 0 };
        if (j.bands != 0) ptr([*]u16, j.bands)[n] = vubands.mask(r.y[0..c], rcp);
        if (r.n & BREAK != 0) {
            o.n = r.n; // the count and its flag: POLY draws nothing
            breaks[nb] = @intCast(n);
            nb += 1;
        }
        n += 1;
    }
    j.n = n;
    j.nbreaks = nb;
}

