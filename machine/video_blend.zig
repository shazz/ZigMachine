// --------------------------------------------------------------------------
// Blend modes and the true-colour key (HW 1.22.0, docs/hardware/HW_API.md "Blend modes"): how a
// plane's layer is mixed over the planes below it, and the machine's own mixer that builds the
// picture when a cart uses them (the browser's stacked canvases can only do source-over).
//
// A plane's LAYER is the PFB as its hwRenderPlane left it; the picture starts from the black tube
// and each enabled plane's layer is folded over it, bottom first. Per 8-bit channel, with c the
// layer's colour, a its alpha and d the picture so far, in integers (FRESCO's mixer,
// fpga/rtl/video/zm_video_mix.v BLEND, computes exactly this):
//
//   P   = round(c * a / 255)                 premultiplied, as putImageData and the RTL do it
//   ALPHA  d' = P + (d * (256 - a) >> 8)     source-over: the 1.21.0 picture, Chrome's (vmix.c)
//   ADD    d' = min(255, d + P)
//   SUB    d' = max(0, d - P)
//   MUL    d' = d * (256 - a + P) >> 8       modulate: white (or a = 0) leaves d, black zeroes it
//
// a = 0 leaves d in every mode. The mode applies where the plane draws on that line: the 640x200
// window of a window mode (normal, scroll, medium, true colour), the whole raster of a full one
// (fullscreen, overscan, medium overscan, true colour full); elsewhere, and on a line the plane
// does not draw, its layer only holds what lies under it and is mixed ALPHA, as before. The mode
// is read per line, after the line's handler and copper record (lineNote).
// --------------------------------------------------------------------------
const memmap = @import("sdk/memmap.zig");

const RW: usize = memmap.RASTER_WIDTH;
const RH: usize = memmap.RASTER_HEIGHT;
const WX0: usize = memmap.RASTER_BORDER_X; // the window's columns
const WX1: usize = WX0 + memmap.RASTER_VIS_WIDTH;

/// What a plane did on one raster line: its mode, whether it drew there, and over what span.
pub const Line = packed struct(u8) {
    mode: u2 = memmap.BLEND_ALPHA,
    drawn: bool = false,
    full: bool = false, // the whole row (a full mode), else the window
    _pad: u4 = 0,
};

/// Plane p's BLEND nibble as the registers hold it now (`regs` is the register block).
pub inline fn nibble(regs: []const u8, p: usize) u4 {
    const w = @as(u16, regs[memmap.REG_BLEND]) | @as(u16, regs[memmap.REG_BLEND + 1]) << 8;
    return @truncate(w >> @intCast(4 * p));
}

/// The key a true-colour plane's line applies: TC_KEY when the plane's key bit is set.
pub inline fn key(regs: []const u8, p: usize) ?u16 {
    if (nibble(regs, p) & memmap.BLEND_KEY == 0) return null;
    return @as(u16, regs[memmap.REG_TC_KEY]) | @as(u16, regs[memmap.REG_TC_KEY + 1]) << 8;
}

/// round(x / 255) for x <= 255 * 255: the mixer's (and vmix.c's) div255.
pub inline fn div255(x: u32) u32 {
    const r = x + 128;
    return (r + (r >> 8)) >> 8;
}

/// One channel: the layer's colour c at alpha a over the picture's d.
pub inline fn channel(mode: u2, c: u8, a: u8, d: u8) u8 {
    const p = div255(@as(u32, c) * a);
    const dd: u32 = d;
    return switch (mode) {
        memmap.BLEND_ALPHA => @intCast(p + ((dd * (256 - @as(u32, a))) >> 8)),
        memmap.BLEND_ADD => @intCast(@min(255, dd + p)),
        memmap.BLEND_SUB => @intCast(dd -| p),
        memmap.BLEND_MUL => @intCast((dd * (256 - @as(u32, a) + p)) >> 8),
    };
}

/// A layer pixel (RGBA, R in the low byte) over a picture pixel (alpha ignored, written 255).
pub inline fn pixel(mode: u2, src: u32, dst: u32) u32 {
    const a: u8 = @truncate(src >> 24);
    var out: u32 = 0xFF00_0000;
    inline for (0..3) |k| {
        const c: u8 = @truncate(src >> (8 * k));
        const d: u8 = @truncate(dst >> (8 * k));
        out |= @as(u32, channel(mode, c, a, d)) << (8 * k);
    }
    return out;
}

// --- the per-line record of the frame's renders ---------------------------------------------------
var lines: [memmap.NB_PLANES][RH]Line = @splat(@splat(.{}));
var full_now = false; // the plane being rendered covers the whole raster
var used = false; // sticky: some line of some plane asked for a mode other than ALPHA

/// renderPlane's start: plane p's lines start undrawn, `full` its geometry this frame.
pub fn planeStart(p: usize, full: bool) void {
    lines[p] = @splat(.{});
    full_now = full;
}

/// A line plane p draws (raster line py), after its handler and copper record.
pub fn lineNote(regs: []const u8, p: usize, py: usize) void {
    const mode: u2 = @truncate(nibble(regs, p));
    lines[p][py] = .{ .mode = mode, .drawn = true, .full = full_now };
    if (mode != memmap.BLEND_ALPHA) used = true;
}

pub fn line(p: usize, py: usize) Line {
    return lines[p][py];
}

/// Whether the host must show the machine's picture: a mode is set now, or was on some line since
/// the cart was declared (a handler may set one mid-frame). hwInit leaves it; a new cart clears it.
pub fn active(regs: []const u8) bool {
    var any = false;
    for (0..memmap.NB_PLANES) |p| any = any or nibble(regs, p) & 3 != 0;
    return any or used;
}

pub fn forget() void {
    used = false;
}

// --- the picture ---------------------------------------------------------------------------------------
// RGBA with alpha 255, the PFB's size, at memmap.MIX_PICTURE: in the machine's part of the shared memory,
// above its data and stack (a static here would be 896 KB of zeros in machine-video.wasm: the memory is
// imported, so the linker writes them out; apps/harness/blend_check.mjs checks the high-water is below it).
fn picture() *[memmap.PFB_PIXELS]u32 {
    return @ptrFromInt(memmap.MIX_PICTURE);
}

pub fn picturePtr() usize {
    return memmap.MIX_PICTURE;
}

/// The tube, under every plane.
pub fn begin() void {
    @memset(picture(), 0xFF00_0000);
}

/// Plane p's layer (the PFB after its render) folded over the picture.
pub fn mixPlane(p: usize, pfb: [*]const u32) void {
    const pic = picture();
    for (0..RH) |y| mixRow(pic[y * RW ..][0..RW], pfb[y * RW ..][0..RW], lines[p][y]);
}

/// One raster row: the line's mode over its span, ALPHA elsewhere.
pub fn mixRow(dst: []u32, src: []const u32, l: Line) void {
    const mode: u2 = if (l.drawn) l.mode else memmap.BLEND_ALPHA;
    const x0: usize = if (l.full) 0 else WX0;
    const x1: usize = if (l.full) RW else WX1;
    for (dst, src, 0..) |*d, s, x| {
        const m = if (x >= x0 and x < x1) mode else memmap.BLEND_ALPHA;
        d.* = pixel(m, s, d.*);
    }
}
