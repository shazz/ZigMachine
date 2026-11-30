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
const vujob = @import("vujob.zig");
const xf = @import("xform.zig");
const vuremote = @import("vuremote.zig");
const vufill = @import("vufill.zig");
const vubuild = @import("vubuild.zig");

comptime {
    if (@sizeOf(vujob.Poly) != @sizeOf(zg.chisel_poly.Poly)) @compileError("vupath: vujob.Poly is not a POLY record");
}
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
/// (and the VU's program) take what is left down to MARGIN, up to MAXP records; where that is under MIN_LIST records (the
/// 32X card: the track library took the window) they live in the tail of the library's stage instead (stage()). A frame
/// past the list overflows (err 3) and the path turns itself off.
fn carve(d: anytype) void {
    const small = @sizeOf(vujob.Job) + BREAKS * 2;
    const free = zg.mem.free();
    if (free < small + MARGIN) return refuse(free, small + MARGIN);
    job = &zg.mem.mustAlloc(vujob.Job, 1)[0];
    breaks = zg.mem.mustAlloc(u16, BREAKS);
    const prog = vuremote.need(); // a VU to run our program on (caps vu1, RACERVU.ZVU on the disk), else 0
    const left = zg.mem.free() -| (MARGIN + (if (prog != 0) prog + 4096 else 0));
    const cap = @min(MAXP, left / @sizeOf(vujob.Poly));
    if (cap >= MIN_LIST) {
        if (prog != 0) _ = vuremote.open(zg.mem.alloc(u8, prog + 4096) orelse &.{}, prog);
        list = zg.mem.mustAlloc(vujob.Poly, cap);
    } else {
        in_stage = true;
        if (!stage(d)) return refuse(free, small + MARGIN + MIN_LIST * @sizeOf(vujob.Poly));
    }
    carved = true;
    zg.Console.log("racer,vu,list,{},{}", .{ list.len, @intFromBool(in_stage) });
}

const MIN_LIST = 1024;
var in_stage: bool = false; // the program and the list are in the library's stage (rewritten by every track or car load)
var stage_stale: bool = true;

/// The program and the list placed in the stage past the frame scratch (setup.zig scratch): again after every drain,
/// since a load may have rewritten the stage (the VU is reopened on the program read again).
fn stage(d: anytype) bool {
    const st: []u8 = d.lib.stage;
    const at = std.mem.alignForward(usize, @intFromPtr(st.ptr) + @import("setup.zig").scratchBytes(), 4096) - @intFromPtr(st.ptr);
    if (at >= st.len) return false;
    var region = st[at..];
    const prog = vuremote.need();
    if (prog != 0 and prog < region.len) {
        _ = vuremote.open(region[0..prog], prog);
        region = region[prog..];
    }
    const cap = @min(MAXP, region.len / @sizeOf(vujob.Poly));
    if (cap < MIN_LIST / 2) return false;
    list = @as([*]vujob.Poly, @ptrCast(@alignCast(region.ptr)))[0..cap];
    stage_stale = false;
    return true;
}

fn refuse(free: usize, need: usize) void {
    no_room = true;
    zg.Console.log("racer,vu,no_room,{},{}", .{ free, need });
}
/// Wait for the job in flight and forget the last answer: before anything rewrites what a job reads or writes (a menu
/// frame's own use of the frame, a track or car load, the path turned off). The next VU frame draws the sky only.
/// Without a VU the job was served in its frame: nothing is in flight (the harness's held job is served here).
pub fn drain() void {
    if (pending) answer();
    drawn = null;
    stage_stale = true; // in_stage: a load may rewrite the stage before the next VU frame
}

/// The job posted last: the VU's answer (waited for), else served here.
fn answer() void {
    if (vuremote.active and vuremote.wait()) adopt(job) else serve(job);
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
    if (!carved and !no_room) carve(d);
    if (carved and in_stage and stage_stale and !stage(d)) {
        refuse(zg.mem.free(), 0);
        carved = false;
    }
    return carved;
}

fn addr(p: anytype) u32 {
    return @intCast(@intFromPtr(p));
}

fn serve(j: *vujob.Job) void {
    vujob.serveHere(j);
    adopt(j);
}

/// Job `j` answered (by the cart or the VU): what the next frame draws.
fn adopt(j: *vujob.Job) void {
    pending = false;
    if (j.err != 0) { // a refused layout or an overflowed list: this frame draws what came back, then the CPU path
        zg.Console.log("racer,vu,err,{},{}", .{ j.err, j.stats[6] });
        on = false;
    }
    drawn = .{ .view = @as(*const cam.View, @ptrCast(@alignCast(&j.view))).*, .yaw = j.yaw, .n = j.n, .nbreaks = j.nbreaks, .stats = j.stats };
}

/// The frame's 3D view through the VU path: its counts for the HUD and the report (the drawn job's).
pub fn frame(d: anytype, fb: *zg.LogicalFB, v: *const cam.View, yaw: u32) bench.Counts {
    if (pending and vuremote.active) answer(); // one job in flight: the slot is rebuilt only once it was answered
    const last = drawn; // the last job's answer: its list is not touched until this frame's serve / FREE
    vubuild.build(d, job, v, yaw, list, breaks);
    pending = true;
    const remote = vuremote.active and !hold and vuremote.kick(job);
    var c = bench.Counts{};
    if (last) |*p| {
        d.p.sky(fb, &p.view, p.yaw);
        vufill.fill(d, fb, list, breaks[0..p.nbreaks], p.n, break_breaks);
        c = .{ .tiles = p.stats[0], .faces = p.stats[1], .verts = p.stats[5], .polys = p.n };
    } else d.p.sky(fb, v, yaw);
    if (remote) vuremote.freeDrawn() // the VU's list phase may overwrite the list now
    else if (!hold) serve(job); // the list is free: CHISEL drew the last one (fill ends with a sync)
    return c;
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
