// --------------------------------------------------------------------------
// ZigOS — CHISEL POLY (HW 1.21.0, capability bit 8 `chisel_poly`, PEREGRINE's CHISEL S2: R85).
// A list of convex polygons (Q4 vertices) that CHISEL scan-converts and fills itself, each span drawn
// as AFFINE's with the texel (colour, 0): no CPU edge walk. The walk is Kestrel Racing's emitter
// (apps/zig/scenes/racer/poly.zig), so a cart that already fills with it gets the same pixels from
// POLY. Ask first: `zg.caps.has(.chisel_poly)`; when clear, walk on the CPU and draw with
// chisel_v2.affine(). The machine is the reference (machine/blitter_poly.zig, blitter_tex.zig doPoly).
// --------------------------------------------------------------------------
const hw = @import("hardware");
const LogicalFB = @import("zigos.zig").LogicalFB;
const v2 = @import("chisel_v2.zig");

/// One polygon of a POLY list: n vertices (3..9; others draw nothing), the colour (the texel's U),
/// the vertices (x, y) in Q4. 40 bytes, as the hardware reads it.
pub const Poly = extern struct {
    n: u8,
    colour: u8,
    _pad: u16 = 0,
    v: [hw.BLIT_POLY_MAXV][2]i16,
};

comptime {
    if (@sizeOf(Poly) != hw.BLIT_POLY_BYTES) @compileError("chisel_poly: Poly must match BLIT_POLY_BYTES");
}

/// The rows and columns a POLY op makes: [y, y + h) x [x, x + w) of the destination.
pub const Clip = struct { x: u16, y: u16, w: u16, h: u16 };

/// Fill `polys` (in cart RAM: CHISEL reads the list itself) on `dst` inside `clip`, each span the texel
/// (colour, 0) of `t` (a 256-texel palette row draws the colours as they are).
pub fn fill(dst: *LogicalFB, t: v2.Texture, polys: []const Poly, clip: Clip, d: v2.Draw) void {
    if (polys.len == 0) return;
    const base: usize = @intCast(hw.hwVideoBase());
    v2.setDest(base, dst);
    v2.setTexture(base, t, d);
    v2.reg(base, u8, hw.BLIT_CON, (if (d.key != null) hw.CON_KEY_EN else 0) | hw.CON_CLIP_EN);
    v2.reg(base, u16, hw.BLIT_CLIP_X, clip.x);
    v2.reg(base, u16, hw.BLIT_CLIP_Y, clip.y);
    v2.reg(base, u16, hw.BLIT_CLIP_W, clip.w);
    v2.reg(base, u16, hw.BLIT_CLIP_H, clip.h);
    v2.reg(base, u32, hw.BLIT_SPAN_BASE, @intCast(@intFromPtr(polys.ptr)));
    v2.reg(base, u16, hw.BLIT_SPAN_COUNT, @intCast(@min(polys.len, 0xFFFF)));
    v2.fire(base, hw.BLIT_CMD_POLY);
}
