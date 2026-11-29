// The oracle of zm_blit_poly (CHISEL S2, R85 phase B): the racer's own emitter (apps/zig/scenes/racer/poly.zig),
// run over a script of polygons, writes the spans it emits. Script lines: `p y_min y_max w colour n x0 y0 ... x(n-1)
// y(n-1)` (Q4 vertices); trace lines: `s y x0 x1 colour` a span, `e` after each polygon.
//   polyspan_ref <script> <trace>
const std = @import("std");
const poly = @import("poly");

var gpa: std.mem.Allocator = undefined;
var out: std.ArrayList(u8) = .empty;

const Rec = struct {
    pub fn span(_: *Rec, y: i32, x0: i32, x1: i32, c: u8) void {
        out.print(gpa, "s {d} {d} {d} {d}\n", .{ y, x0, x1, c }) catch unreachable;
    }
    pub fn shade(_: *Rec, _: i32, _: i32, _: i32) void {}
    pub fn light(_: *Rec, _: i32, _: i32, _: i32) void {}
};

pub fn main(init: std.process.Init) !void {
    gpa = init.arena.allocator();
    var args = init.minimal.args.iterate();
    _ = args.next();
    const script = args.next() orelse return error.Usage;
    const trace = args.next() orelse return error.Usage;
    const text = try std.Io.Dir.cwd().readFileAlloc(init.io, script, gpa, .limited(1 << 26));
    var rec = Rec{};
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var t = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, t.next() orelse continue, "p")) continue;
        var v: [5]i32 = undefined;
        for (&v) |*x| x.* = try std.fmt.parseInt(i32, t.next().?, 10);
        var xs: [poly.MAXV]i16 = undefined;
        var ys: [poly.MAXV]i16 = undefined;
        const n: usize = @intCast(v[4]);
        for (0..n) |k| {
            xs[k] = try std.fmt.parseInt(i16, t.next().?, 10);
            ys[k] = try std.fmt.parseInt(i16, t.next().?, 10);
        }
        var em = poly.Emitter(Rec){ .sink = &rec, .y_min = v[0], .y_max = v[1], .w = v[2] };
        em.poly(xs[0..n], ys[0..n], @intCast(v[3]));
        try out.appendSlice(gpa, "e\n");
    }
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = trace, .data = out.items });
}
