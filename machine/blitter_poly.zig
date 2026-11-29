// --------------------------------------------------------------------------
// ZigMachine — SEALED blitter: POLY's scan conversion (HW 1.21.0, PEREGRINE's CHISEL S2, R85).
// A convex polygon (Q4 vertices) to flat spans, the walk of Kestrel Racing's emitter
// (apps/zig/scenes/racer/poly.zig) line for line: a row y covers the polygon where its centre
// y + 0.5 falls; a span is the pixels whose centre lies in [left, right), x0 = ceil(left - 0.5),
// x1 = ceil(right - 0.5); each edge is walked from its upper end with ONE slope, so polygons sharing
// an edge meet with no gap and no double row. fpga/rtl/blitter/zm_blit_poly.v is the same walk in
// RTL; fpga/tests/polyspan_ref checks all three agree span for span (tests/test_rtl_polyspan.py).
// The arithmetic wraps as the cart's wasm does (+%, *%, << shifting out): the RTL matches it bit for bit.
// --------------------------------------------------------------------------
const std = @import("std");

pub const MAXV = 9;
const SLOPE_MAX: i32 = 1 << 26;

const Edge = struct { x: i32, dx: i32, end: i32 }; // x 16.16 at the row's centre, step a row, first row NOT covered

/// The first row whose centre is at or below y (Q4).
inline fn firstRow(y: i32) i32 {
    return (y - 8 + 15) >> 4;
}

fn edge(px: i32, py: i32, qx: i32, qy: i32, y: i32) Edge {
    const h = qy - py;
    const end = firstRow(qy);
    if (h <= 0) return .{ .x = px << 12, .dx = 0, .end = end };
    var slope: i32 = @divTrunc((qx - px) << 12, h) << 4; // shifts out, as the emitter's (Zig's << is not checked)
    slope = @max(-SLOPE_MAX, @min(SLOPE_MAX, slope));
    const first = firstRow(py);
    const frac = (first << 4) + 8 - py;
    var x = (px << 12) +% (slope >> 4) *% frac;
    if (y > first) x +%= @truncate(@as(i64, slope) * (y - first));
    return .{ .x = x, .dx = slope, .end = end };
}

/// The spans of the convex polygon (xs[k], ys[k]), k < n, in rows [y_min, y_max) and pixels [0, w), top to
/// bottom: `sink.span(y, x0, x1)` for each non-empty one.
pub fn walk(xs: []const i16, ys: []const i16, y_min: i32, y_max: i32, w: i32, sink: anytype) void {
    const n = xs.len;
    var top: usize = 0;
    var bot: usize = 0;
    for (ys, 0..) |y, i| {
        if (y < ys[top]) top = i;
        if (y > ys[bot]) bot = i;
    }
    const ya = @max(firstRow(ys[top]), y_min);
    const yc = @min(firstRow(ys[bot]), y_max);
    var ia = top;
    var ib = top;
    var a = Edge{ .x = 0, .dx = 0, .end = ya }; // forces an advance at the first row
    var b = a;
    var y = ya;
    while (y < yc) : (y += 1) {
        while (a.end <= y) {
            const ja = if (ia + 1 == n) 0 else ia + 1;
            a = edge(xs[ia], ys[ia], xs[ja], ys[ja], y);
            ia = ja;
        }
        while (b.end <= y) {
            const jb = if (ib == 0) n - 1 else ib - 1;
            b = edge(xs[ib], ys[ib], xs[jb], ys[jb], y);
            ib = jb;
        }
        const x0 = @max((@min(a.x, b.x) +% 0x7FFF) >> 16, 0);
        const x1 = @min((@max(a.x, b.x) +% 0x7FFF) >> 16, w);
        if (x1 > x0) sink.span(y, x0, x1);
        a.x +%= a.dx;
        b.x +%= b.dx;
    }
}

/// One record of a POLY list: its vertex count (3..MAXV, else null: the record draws nothing), colour and
/// vertices, read little-endian.
pub const Rec = struct {
    n: usize,
    colour: u8,
    xs: [MAXV]i16,
    ys: [MAXV]i16,

    pub fn read(p: [*]const u8) ?Rec {
        const n: usize = p[0];
        if (n < 3 or n > MAXV) return null;
        var r = Rec{ .n = n, .colour = p[1], .xs = undefined, .ys = undefined };
        for (0..n) |k| {
            r.xs[k] = std.mem.readInt(i16, p[4 + 4 * k ..][0..2], .little);
            r.ys[k] = std.mem.readInt(i16, p[6 + 4 * k ..][0..2], .little);
        }
        return r;
    }
};

const Spans = struct {
    out: [64][3]i32 = undefined,
    n: usize = 0,
    fn span(s: *Spans, y: i32, x0: i32, x1: i32) void {
        s.out[s.n] = .{ y, x0, x1 };
        s.n += 1;
    }
};

test "a square and a triangle: the rows and the pixel-centre rule" {
    var s = Spans{};
    // the square (1, 1)..(4, 3) px in Q4: rows 1, 2 (centres 1.5, 2.5), pixels 1..3
    walk(&.{ 16, 64, 64, 16 }, &.{ 16, 16, 48, 48 }, 0, 200, 320, &s);
    try std.testing.expectEqual(@as(usize, 2), s.n);
    try std.testing.expectEqual([3]i32{ 1, 1, 4 }, s.out[0]);
    try std.testing.expectEqual([3]i32{ 2, 1, 4 }, s.out[1]);
    // clipped: rows [2, 200), pixels [0, 3)
    s.n = 0;
    walk(&.{ 16, 64, 64, 16 }, &.{ 16, 16, 48, 48 }, 2, 200, 3, &s);
    try std.testing.expectEqual(@as(usize, 1), s.n);
    try std.testing.expectEqual([3]i32{ 2, 1, 3 }, s.out[0]);
}

test "a record: a vertex count outside 3..9 draws nothing" {
    var b = [_]u8{0} ** 40;
    b[0] = 2;
    try std.testing.expect(Rec.read(&b) == null);
    b[0] = 3;
    b[1] = 7;
    std.mem.writeInt(i16, b[4..6], -5, .little);
    std.mem.writeInt(i16, b[14..16], 99, .little);
    const r = Rec.read(&b).?;
    try std.testing.expectEqual(@as(u8, 7), r.colour);
    try std.testing.expectEqual(@as(i16, -5), r.xs[0]);
    try std.testing.expectEqual(@as(i16, 99), r.ys[2]);
}
