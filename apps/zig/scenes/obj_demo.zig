// --------------------------------------------------------------------------
// OBJ 3D demo: a Wavefront OBJ (zigos/utils/obj_loader.zig), a procedural
// sphere or the GLENZ NEST, spun and drawn in nine shading modes, in fixed
// point. It is also the board's polygon benchmark: the top lines show V/F and,
// where the host has a clock, the fps and the cart's own time a frame.
//
//   keys 1-5    the OBJECT: icosahedron, gem, sphere, GLENZ NEST (GLENZ there
//               shows key C's split), RNO CUBE (Natrium's cube, best in ENVMAP)
//   S           the SHADING: FLAT, GLENZ, WIRE, SOFT (CPU fill), GOURAUD, HIDDEN,
//               DOTS, TEXTURE, ENVMAP (the last two: one CHISEL AFFINE op a
//               frame, set up with ZM-X mulsh, obj/texmap.zig)
//   + / -       the sphere's resolution (13 levels, 36 to 3968 faces)
//   C           where faces/edges go: CHISEL, the CPU below 8/16/24/48 rows, or the CPU
//   B / V / N   the RADIAL BLUR experiment (obj/blurctl.zig): B OFF > FEEDBACK >
//               MULTIPASS > TC FEEDBACK > TC MULTIPASS (a true-colour glow ADDED over the object), V the centre (screen / object / orbiting light), N the
//               strength (3 levels); the glow is its own plane under the object's
//   Esc         back to the menu
// The cart owns the keyboard (+ / - and the digits come through key()).
//
// Per frame it is all integers (obj/fixed3d.zig): a Q14 rotation matrix, one
// divide per vertex, culling by screen winding, a radix depth sort, and the
// faces and edges split between CHISEL and the CPU by size (obj/draw.zig).
// Only the box the object covered last frame is erased. The object is on plane
// 1; plane 0 is the blur's (off unless B), so FRESCO composites glow under it.
// --------------------------------------------------------------------------
const std = @import("std");
const zg = @import("zigos");
const fx = @import("obj/fixed3d.zig");
const fmesh = @import("obj/fmesh.zig");
const sphere = @import("obj/sphere.zig");
const nest = @import("obj/nest.zig");
const rnocube = @import("obj/rnocube.zig");
const xform = @import("obj/xform.zig");
const draw = @import("obj/draw.zig");
const pal = @import("obj/palette.zig");
const Hud = @import("obj/hud.zig").Hud;
const textures = @import("obj/textures.zig");
const blurctl = @import("obj/blurctl.zig");
const MAX_SPANS = 16384; // the AFFINE list: 384 KB of cart RAM

const MODELS = [_][]const u8{
    @embedFile("../assets/obj/icosahedron.obj"),
    @embedFile("../assets/obj/gem.obj"),
};
const OBJECTS = [_][]const u8{ "ICOSAHEDRON", "GEM", "SPHERE", "GLENZ NEST", "RNO CUBE" };
const SPHERE: u8 = 2;
const NEST: u8 = 3;
const RNO: u8 = 4; // Natrium's chamfered cube (obj/rnocube.zig)
const K_ESC: u32 = 0xE012;
const OBJ_PLANE = 1; // the blur's glow is plane 0, under it
// The old f32 steps a frame (0.019, 0.027, 0.011 rad) as Angles.
const STEP = [3]fx.Angle{ fx.angle(0.019), fx.angle(0.027), fx.angle(0.011) };

pub const Demo = struct {
    blitter: zg.Blitter = .{},
    os: *zg.ZigOS = undefined,
    // From the cart RAM arena once, in init(): the OBJ text's f32 mesh, the
    // integer mesh the frame uses, and the frame's working arrays.
    loader: *zg.obj.Mesh = undefined,
    mesh: *fmesh.Mesh = undefined,
    frame: *xform.Frame = undefined,
    spans: []zg.chisel_v2.Span = &.{},
    tex: []u8 = &.{},
    hud: Hud = .{},
    blur: blurctl.Ctl = .{},
    object: u8 = 0,
    mode: draw.Mode = .flat,
    level: u8 = 0, // the sphere's
    split: u8 = draw.DEFAULT_SPLIT, // CPU / CHISEL split preset (key C)
    ang: [3]fx.Angle = .{ 0, 0, 0 },
    drawn: [4]i32 = .{ 0, 0, -1, -1 }, // last frame's box, x0 y0 x1 y1
    full_clear: bool = true,
    wants_quit: bool = false,

    pub fn init(self: *Demo, zigos: *zg.ZigOS) void {
        self.* = .{}; // the cart is `undefined` (zeroed), not default-initialised
        self.loader = &zg.mem.mustAlloc(zg.obj.Mesh, 1)[0];
        self.mesh = &zg.mem.mustAlloc(fmesh.Mesh, 1)[0];
        self.frame = &zg.mem.mustAlloc(xform.Frame, 1)[0];
        self.spans = zg.mem.mustAlloc(zg.chisel_v2.Span, MAX_SPANS);
        self.tex = zg.mem.mustAlloc(u8, 2 * textures.BYTES);
        textures.wall(self.tex[0..textures.BYTES]);
        textures.natrium(self.tex[textures.BYTES..]);
        self.os = zigos;
        self.blitter.init();
        self.blur.init(&zigos.lfbs[0]);
        const fb = &zigos.lfbs[OBJ_PLANE];
        fb.is_enabled = true;
        pal.fixed(fb);
        zigos.setBackgroundColor(.{ .r = 6, .g = 8, .b = 18, .a = 255 });
        self.selectObject(0);
    }

    fn selectObject(self: *Demo, o: u8) void {
        self.object = o;
        switch (o) {
            SPHERE => sphere.build(self.mesh, sphere.LEVELS[self.level]),
            NEST => nest.build(self.mesh),
            RNO => rnocube.build(self.mesh),
            else => self.loadObj(MODELS[o]),
        }
        zg.Console.log("obj: object {} -> {} verts, {} faces", .{ o, self.mesh.nverts, self.mesh.nfaces });
        self.palette();
    }

    /// The mode's palette; GLENZ NEST has its own GLENZ one (red and white).
    fn palette(self: *Demo) void {
        pal.program(&self.os.lfbs[OBJ_PLANE], self.mode, self.object == NEST);
        self.blur.lumaTable(&self.os.lfbs[OBJ_PLANE]);
    }

    /// The OBJ text through the loader (f32, once a model), into the Q14 mesh.
    fn loadObj(self: *Demo, text: []const u8) void {
        const src = self.loader;
        src.load(text);
        const m = self.mesh;
        m.nverts = src.nverts;
        for (src.verts[0..src.nverts], 0..) |v, i| m.verts[i] = .{ fmesh.q14(v.x), fmesh.q14(v.y), fmesh.q14(v.z), 0 };
        m.nfaces = src.nfaces;
        for (src.faces[0..src.nfaces], 0..) |f, i| m.faces[i] = .{ .a = f.a, .b = f.b, .c = f.c };
        m.finish();
    }

    pub fn ownsKeyboard(self: *Demo) u32 {
        _ = self;
        return 1;
    }

    pub fn key(self: *Demo, cp: u32) void {
        switch (cp) {
            K_ESC => self.wants_quit = true,
            '1'...'5' => self.selectObject(@intCast(cp - '1')),
            's', 'S' => {
                self.mode = @enumFromInt((@intFromEnum(self.mode) + 1) % draw.NAMES.len);
                self.palette();
            },
            'c', 'C' => self.split = (self.split + 1) % @as(u8, draw.SPLITS.len),
            'b', 'B' => self.blur.cycleMode(&self.os.lfbs[0], &self.os.lfbs[blurctl.TC_PLANE]),
            'v', 'V' => self.blur.cycleWhere(),
            'n', 'N' => self.blur.cycleLevel(),
            '+', '=' => self.resolution(1),
            '-', '_' => self.resolution(-1),
            else => {},
        }
    }

    /// The host's 1-7 switch, for a host that still sends it: 1-4 pick the object.
    pub fn setShadeMode(self: *Demo, m: u32) void {
        if (m < OBJECTS.len) self.selectObject(@intCast(m));
    }

    fn resolution(self: *Demo, d: i8) void {
        if (self.object != SPHERE) return; // the OBJ models have one resolution
        const l = @as(i16, self.level) + d;
        if (l < 0 or l >= sphere.LEVELS.len) return;
        self.level = @intCast(l);
        self.selectObject(SPHERE);
    }

    pub fn update(self: *Demo, zigos: *zg.ZigOS, dt: f32) void {
        _ = zigos;
        _ = dt;
        self.hud.workStart();
        for (0..3) |k| self.ang[k] +%= STEP[k];
        const m = fx.rotation(self.ang[0], self.ang[1], self.ang[2]);
        self.frame.transform(self.mesh, &m, self.mode == .gouraud);
        if (self.mode == .envmap) self.frame.envCoords(self.mesh, &m);
    }

    pub fn render(self: *Demo, zigos: *zg.ZigOS, dt: f32) void {
        _ = dt;
        const fb = &zigos.lfbs[OBJ_PLANE];
        self.erase(fb);
        const split = draw.SPLITS[self.split];
        draw.draw(.{ .fb = fb, .b = &self.blitter, .m = self.mesh, .fr = self.frame, .split = split, .spans = self.spans, .tex = self.tex }, self.mode);
        self.drawn = self.frame.box;
        self.hud.blurStart();
        self.blur.run(fb, &zigos.lfbs[0], self.drawn);
        self.hud.blurEnd();
        var bbuf: [32]u8 = undefined;
        const level: ?u8 = if (self.object == SPHERE) self.level else null;
        self.hud.draw(zigos, fb, .{ .mode = draw.NAMES[@intFromEnum(self.mode)], .object = OBJECTS[self.object], .level = level, .split = split.name, .v = self.mesh.nverts, .f = self.mesh.nfaces, .blur = self.blur.status(&bbuf), .blur_on = self.blur.mode != .off });
        self.hud.workEnd();
    }

    /// The whole plane once, then only the box last frame's object covered.
    fn erase(self: *Demo, fb: *zg.LogicalFB) void {
        if (self.full_clear) {
            self.blitter.clear(fb, 0);
            self.full_clear = false;
            return;
        }
        const x0 = @max(self.drawn[0], 0);
        const y0 = @max(self.drawn[1], 0);
        const x1 = @min(self.drawn[2], @as(i32, fb.fb_w) - 1);
        const y1 = @min(self.drawn[3], @as(i32, fb.fb_h) - 1);
        if (x1 < x0 or y1 < y0) return;
        self.blitter.fill(fb, @intCast(x0), @intCast(y0), @intCast(x1 - x0 + 1), @intCast(y1 - y0 + 1), 0);
    }
};
