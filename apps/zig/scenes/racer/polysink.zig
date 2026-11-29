// --------------------------------------------------------------------------
// RACER: the third fill path (R85 phase B, PEREGRINE's CHISEL S2): the kept polygons go to CHISEL
// as POLY records (zg.chisel_poly, 40 bytes each) and CHISEL scan-converts them itself with the
// emitter's own walk (machine/blitter_poly.zig = poly.zig), so the CPU stores 11 words a polygon
// instead of walking its edges. Asked for (zg.caps.has(.chisel_poly)) and opt-in (key P, Shift+P); without
// the unit the AFFINE path runs. The pixels are the CPU fill's (racer_poly.mjs). A car's shadow or
// smoke reads the plane: the records before it fire, CHISEL is synced, and the CPU darkens through
// the AffineSink as before. Records in two halves of PER: one runs while the other fills (each
// hwBlit waits for the previous op, so a half is free again when the next op fires).
// No counts of spans or pixels: CHISEL makes them (the bench reports the polygons only).
// --------------------------------------------------------------------------
const zg = @import("zigos");
const frame = @import("frame.zig");
const poly = @import("poly.zig");
const sinks = @import("sinks.zig");
const types = @import("types.zig");
const xf = @import("xform.zig");

const Poly = zg.chisel_poly.Poly;
/// Set by racer_poly.mjs --break (key ?): each record loses its last vertex, so the view must differ.
pub var break_short: bool = false;
pub const PER = 128; // records a half (5 KB)
const CLIP = zg.chisel_poly.Clip{ .x = 0, .y = xf.Y0, .w = 320, .h = xf.Y1 - xf.Y0 };

pub const PolySink = struct {
    buf: []Poly = &.{}, // 2 * PER, carved at the first use (no cart RAM unless the path is chosen)
    half: usize = 0,
    n: usize = 0,
    ops: u32 = 0,

    /// The unit is there and the records' RAM is carved: the path may run.
    pub fn ready(self: *PolySink) bool {
        if (!zg.caps.has(.chisel_poly)) return false;
        if (self.buf.len == 0) self.buf = zg.mem.alloc(Poly, 2 * PER) orelse return false;
        return true;
    }

    fn push(self: *PolySink, aff: *sinks.AffineSink, xs: []const i16, ys: []const i16, c: u8) void {
        if (self.n == PER) self.flush(aff);
        const r = &self.buf[self.half * PER + self.n];
        r.n = @intCast(if (break_short) xs.len - 1 else xs.len);
        r.colour = c;
        r._pad = 0; // reserved by HW 1.21.0's record: always 0
        for (xs, ys, 0..) |x, y, k| r.v[k] = .{ x, y };
        self.n += 1;
    }

    /// Fire this half's records as one POLY op and go on in the other half.
    pub fn flush(self: *PolySink, aff: *sinks.AffineSink) void {
        if (self.n != 0) {
            zg.chisel_poly.fill(aff.fb, sinks.TEX, self.buf[self.half * PER ..][0..self.n], CLIP, .{});
            self.ops += 1;
            aff.fired = true; // WHY: the next shadow's sync must wait for this op, as for an AFFINE one
        }
        self.half ^= 1;
        self.n = 0;
    }
};

/// frame.emit's order through POLY: fills as records, shadows and smoke through the AffineSink's emitter.
pub fn emit(f: *frame.Frame, ps: *PolySink, em: *poly.Emitter(sinks.AffineSink)) void {
    for (f.order[0..f.stats.polys]) |i| {
        const r = &f.kept[i];
        const n = r.n & types.COUNT;
        const xs = r.x[0..n];
        const ys = r.y[0..n];
        if (r.n & (types.SHADOW | types.LIGHT) == 0) {
            ps.push(em.sink, xs, ys, r.c);
            continue;
        }
        ps.flush(em.sink); // the records under it drawn before the plane is read
        if (r.n & types.SHADOW != 0) em.shadow(xs, ys) else em.light(xs, ys);
    }
    ps.flush(em.sink);
}
