// --------------------------------------------------------------------------
// RACER: the VU bench (R85 improvement 6 phase C, docs/hardware/studies/PEREGRINE_VU.md). ONE source,
// two builds: the VU's rv32 program (apps/zig/racer_vu.zig, run on the core in Verilator by
// fpga/tests/test_vu_bench.py) and the native host (apps/zig/racer_vu_host.zig, the reference). The
// racer's own geometry code (xform, frame, project, clip) runs on a real track at its eight fixed
// poses; each pose reports its stage cycles (the Clock: the core's counter, 0 on the host) and CRCs
// of what the stages wrote, so the two builds are compared word for word.
//
// Poses: the 8 fixed ones, then 4 cockpit views at the cockpit's near plane. Per pose: the transform kernel (xf.get over EVERY vertex of the track: rotate, outcodes, guard,
// rcp + project), then the frame's visibility, collect (cull + transform through the cache + clip +
// key + push) and sort, as view.zig runs them. No ZigOS import.
// --------------------------------------------------------------------------
const std = @import("std");
const cam = @import("cam.zig");
const clip = @import("clip.zig");
const frame = @import("frame.zig");
const trk = @import("trk.zig");
const xf = @import("xform.zig");

/// The 8 fixed poses, then 4 cockpit views at the cockpit's near plane (the clip's worst case: near-plane splits).
pub const POSES = 12;
pub const R = 8; // the draw distance a 32X race runs
/// Words a pose reports: cycles of the transform kernel, of visibility, collect and sort; the vertices,
/// kept polygons and the collect's other counts; the CRCs of the transformed entries and of the frame.
pub const WORDS = 13;

/// Cart RAM the bench carves for a track: the vertex cache, the frame's lists, the face stamps.
pub fn arenaBytes(nv: usize, nf: usize) usize {
    return nv * @sizeOf(xf.Entry) + frame.MAXP * (@sizeOf(frame.Rec) + 4) + (frame.BUCKETS + 1) * 4 + nf * 4 + 64;
}

const Arena = struct {
    buf: []u8,
    at: usize = 0,

    fn take(self: *Arena, comptime T: type, n: usize) []T {
        const a = std.mem.alignForward(usize, self.at, @alignOf(T));
        self.at = a + n * @sizeOf(T);
        const p: [*]T = @ptrCast(@alignCast(self.buf[a..].ptr));
        return p[0..n];
    }
};

fn frameIn(ar: *Arena, nv: usize, nf: usize) frame.Frame {
    const e = ar.take(xf.Entry, nv);
    @memset(e, std.mem.zeroes(xf.Entry));
    const seen = ar.take(frame.Stamp, nf);
    @memset(seen, 0);
    const fkey = ar.take(u16, nf);
    @memset(fkey, 0);
    return .{
        .cache = .{ .e = e },
        .kept = ar.take(frame.Rec, frame.MAXP),
        .key = ar.take(u16, frame.MAXP),
        .order = ar.take(u16, frame.MAXP),
        .count = &ar.take([frame.BUCKETS + 1]u32, 1)[0],
        .seen = seen,
        .fkey = fkey,
    };
}

fn crcEntries(es: []const xf.Entry) u32 {
    var h = std.hash.Crc32.init();
    for (es) |e| {
        const w = [6]i32{ e.v[0], e.v[1], e.v[2], e.rej, e.guard, if (e.guard == 0) (@as(i32, e.sx) << 16) | @as(u16, @bitCast(e.sy)) else 0 };
        h.update(std.mem.asBytes(&w));
    }
    return h.final();
}

fn crcFrame(f: *const frame.Frame) u32 {
    var h = std.hash.Crc32.init();
    for (f.order[0..f.stats.polys]) |i| {
        const r = &f.kept[i];
        const n = r.n & 0x3F;
        h.update(&[_]u8{ r.n, r.c });
        h.update(std.mem.sliceAsBytes(r.x[0..n]));
        h.update(std.mem.sliceAsBytes(r.y[0..n]));
        h.update(std.mem.asBytes(&f.key[i]));
    }
    return h.final();
}

/// Run the bench on the track file `blob` (its bytes, 4-aligned), carving from `mem`; `out` gets WORDS a pose.
pub fn run(comptime Clock: type, blob: []align(4) const u8, mem: []u8, out: *[POSES * WORDS]u32) !void {
    const t = try trk.parse(blob);
    var ar = Arena{ .buf = mem };
    if (arenaBytes(t.verts.len, t.faces.len) > mem.len) return error.NoRoom;
    var f = frameIn(&ar, t.verts.len, t.faces.len);
    for (0..POSES) |k| {
        const cockpit = k >= cam.POSES;
        const p = if (cockpit) cam.lapPose(&t, @intCast((k - cam.POSES) * (cam.LAP_FRAMES / 4)), .cockpit) else cam.fixedPose(&t, @intCast(k));
        const v = cam.view(p);
        clip.near = if (cockpit) clip.NEAR_COCKPIT else clip.NEAR;
        const o = out[k * WORDS ..][0..WORDS];
        f.cache.next();
        const c0 = Clock.now();
        for (0..t.verts.len) |id| _ = xf.get(&f.cache, &v, t.verts, @intCast(id));
        const c1 = Clock.now();
        o[11] = crcEntries(f.cache.e[0..t.verts.len]);
        const c1b = Clock.now();
        f.visibility(&t, &v, R);
        const c2 = Clock.now();
        f.collect(&t, &v, true);
        const c3 = Clock.now();
        f.sort();
        const c4 = Clock.now();
        o[0] = c1 -% c0;
        o[1] = c2 -% c1b;
        o[2] = c3 -% c2;
        o[3] = c4 -% c3;
        const s = f.stats;
        o[4] = @intCast(t.verts.len);
        o[5] = s.verts;
        o[6] = s.polys;
        o[7] = s.faces;
        o[8] = s.back;
        o[9] = s.rejected;
        o[10] = s.clipped;
        o[12] = crcFrame(&f);
    }
}
