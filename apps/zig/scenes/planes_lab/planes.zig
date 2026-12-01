// --------------------------------------------------------------------------
// PLANES LAB: building the planes of a configuration and redrawing their lines.
//
// A configuration change starts from a clean machine (ZigOS.resetForScene: every plane NORMAL,
// no handler, no list, the VRAM pool empty) and builds each enabled plane by its kind. The
// overscan planes open their borders with a copper list (FLICK every line, plane 0 of the
// list's work), not openBorders' CPU handler, so "raster off" has no CPU handler on any line.
// The raster drives palette entry 0 (the paper) of the lowest enabled 8-bit plane, from a table
// a PHYSICAL line: through zg.copper's list (the machine applies it) or a CPU HBL handler.
// --------------------------------------------------------------------------
const zg = @import("zigos");
const cfg = @import("config.zig");
const pat = @import("pattern.zig");
const ZigOS = zg.ZigOS;
const LogicalFB = zg.LogicalFB;

pub const HUD_ROWS = 48; // six 8x8 text lines at the window's top, on the top plane

pub const Tables = struct {
    t8: [cfg.NB_PLANES][]u8,
    t16: [cfg.NB_PLANES][]u16,
};

pub const Plane = struct {
    kind: cfg.Kind = .normal,
    on: bool = false,
    tc: ?zg.tc.Fb = null,
    hud: bool = false, // the top plane: its HUD rows are never redrawn
};

// One copper table a plane (slot 0 = palette entry 0), module scope as zg.copper wants.
var ctab: [cfg.NB_PLANES][1]zg.copper.Table = undefined;
var flick: [cfg.NB_PLANES]bool = .{false} ** cfg.NB_PLANES;
pub var break_hbl = false; // planes_lab_check.mjs --break raster: the handler reads the next line's colour

pub fn build(os: *ZigOS, c: cfg.Config, out: *[cfg.NB_PLANES]Plane) void {
    os.resetForScene();
    os.setTruecolorKeyColour(cfg.TC_KEY);
    for (out, 0..) |*pl, p| {
        pl.* = .{ .kind = c.kinds[p], .on = c.enabled(p), .hud = c.top() == p and c.hud };
        if (!pl.on) continue;
        const fb = &os.lfbs[p];
        switch (pl.kind) {
            .normal => {},
            .overscan => fb.setOverscanBuffer(),
            .tc => pl.tc = fb.setTruecolorPlane(.window),
            .tc_full => pl.tc = fb.setTruecolorPlane(.full),
        }
        if (!pl.kind.truecolor()) palette(fb, p);
        fb.setBlendMode(@enumFromInt(@intFromEnum(c.blend[p]))); // HW 1.22.0 (reset: ALPHA, no key)
        if (pl.kind.truecolor()) fb.setTruecolorKey(c.key);
        flick[p] = pl.kind == .overscan;
        if (c.rasterPlane() == p) installRaster(fb, c.raster) else if (flick[p]) {
            zg.copper.install(fb, &.{0}, &ctab[p], .{ .flicker = true });
        }
        fb.is_enabled = true;
    }
}

fn palette(fb: *LogicalFB, p: usize) void {
    fb.setPaletteEntry(0, .{ .r = 0, .g = 0, .b = 0, .a = 0 }); // transparent: the planes under show
    for (0..pat.RAMP) |s| {
        const h = pat.hue(p, s);
        fb.setPaletteEntry(@intCast(1 + s), .{ .r = h.r, .g = h.g, .b = h.b, .a = 255 });
    }
    fb.setPaletteEntry(pat.HUD_INK, .{ .r = 255, .g = 255, .b = 255, .a = 255 });
    fb.setPaletteEntry(pat.HUD_PAPER, .{ .r = 0, .g = 0, .b = 0, .a = 255 });
}

fn installRaster(fb: *LogicalFB, r: cfg.Raster) void {
    const p = fb.id;
    if (r == .copper) return zg.copper.install(fb, &.{0}, &ctab[p], .{ .flicker = flick[p] });
    for (&ctab[p][0]) |*v| v.* = 0;
    fb.setFrameBufferHBLHandlerPure(if (flick[p]) zg.OVERSCAN_MAGIC_X else 0, rasterHbl);
}

// PURE: plane p's own palette and flickerBorder(), from its table and the line.
fn rasterHbl(fb: *LogicalFB, _: *ZigOS, line: u16, _: u16) void {
    const p = fb.id;
    if (flick[p]) fb.flickerBorder();
    var row: usize = if (fb.hblLinesArePhysical()) line else @as(usize, line) + 40;
    if (break_hbl) row += 1;
    if (row >= pat.ROWS) return;
    const v = ctab[p][0][row];
    if (fb.palette[0] != v) fb.palette[0] = v;
}

/// This frame's raster table (the bar at the frame's place) on plane p.
pub fn raster(p: usize, fc: u32) void {
    const top = pat.barTop(fc);
    for (&ctab[p][0], 0..) |*v, row| {
        const c = pat.rasterColour(row, top);
        const w = (zg.Color{ .r = c.r, .g = c.g, .b = c.b, .a = 255 }).toRGBA();
        if (v.* != w) v.* = w;
    }
}

/// `n` of plane p's drawable lines from the y0-th (wrapping) at phase `phase`: every buffer row
/// but the top plane's HUD rows, so a band never lands where nothing is drawn.
pub fn draw(os: *ZigOS, t: *const Tables, pls: *const [cfg.NB_PLANES]Plane, p: usize, y0: usize, n: usize, phase: u32) void {
    const pl = &pls[p];
    const h: usize = pl.kind.height();
    const w: usize = pl.kind.width();
    const hud_lo: usize = if (pl.kind.full()) 40 else 0;
    const skip: usize = if (pl.hud) HUD_ROWS else 0;
    const rows = h - skip;
    for (0..@min(n, rows)) |i| {
        const k = (y0 + i) % rows;
        const y = if (k < hud_lo) k else k + skip;
        const src = ((y + phase) % pat.PERIOD) * pat.W;
        if (pl.tc) |fb| {
            @memcpy(fb.row(y)[0..w], t.t16[p][src..][0..w]);
        } else {
            const fb = &os.lfbs[p];
            @memcpy(fb.fb[y * fb.stride ..][0..w], t.t8[p][src..][0..w]);
        }
    }
}

/// Is plane p's raster (or its border FLICK) a list the machine applies, or a CPU handler.
pub fn listLive(os: *ZigOS, p: usize) bool {
    return os.lfbs[p].copperBuffer() != null;
}
