// --------------------------------------------------------------------------
// RACER: the VU path's fill (vupath.zig, R85 phase C): a job's answer drawn. POLY over each range of records between
// the breaks (CHISEL scan-converts them), a break record (a shadow or a smoke puff) through the AffineSink's emitter,
// which reads the plane; without POLY (KESTREL) every record through the emitter: the same pixels either way.
// --------------------------------------------------------------------------
const zg = @import("zigos");
const poly = @import("poly.zig");
const sinks = @import("sinks.zig");
const types = @import("types.zig");
const vujob = @import("vujob.zig");
const xf = @import("xform.zig");

const CLIP = zg.chisel_poly.Clip{ .x = 0, .y = xf.Y0, .w = 320, .h = xf.Y1 - xf.Y0 };

/// A job's list: POLY over each range between breaks, a break record on the CPU (it reads the plane).
pub fn fill(d: anytype, fb: *zg.LogicalFB, list: []const vujob.Poly, breaks: []const u16, n_recs: u32, skip_breaks: bool) void {
    const aff = &d.p.aff;
    aff.begin(fb);
    var e = poly.Emitter(sinks.AffineSink){ .sink = aff, .y_min = xf.Y0, .y_max = xf.Y1, .w = 320 };
    const has_poly = zg.caps.has(.chisel_poly);
    var s: usize = 0;
    for (breaks) |b| {
        fire(aff, &e, list[s..b], has_poly);
        const r = &list[b];
        var xs: [types.MAXV]i16 = undefined;
        var ys: [types.MAXV]i16 = undefined;
        const n = r.n & types.COUNT;
        for (0..n) |k| {
            xs[k] = r.v[k][0];
            ys[k] = r.v[k][1];
        }
        if (skip_breaks) {} else if (r.n & types.SHADOW != 0) e.shadow(xs[0..n], ys[0..n]) else e.light(xs[0..n], ys[0..n]);
        s = b + 1;
    }
    fire(aff, &e, list[s..n_recs], has_poly);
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

