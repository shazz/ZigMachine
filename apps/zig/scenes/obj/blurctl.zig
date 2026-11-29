// --------------------------------------------------------------------------
// OBJ demo: the RADIAL BLUR experiment's state and glue (kernel: blur.zig).
//
//   B  BLUR     OFF -> FEEDBACK -> MULTIPASS -> TC FEEDBACK -> TC MULTIPASS (the last two, blurtc.zig:
//              a true-colour glow ADDED over the object, only where the machine has fresco_blend)
//   V  CENTRE   screen centre -> object centre -> a light orbiting it
//   N  STRENGTH 3 levels (zoom per pass / frame, blur.zig LADDER, FEEDBACK)
//
// The blur is its OWN FRESCO plane (lfbs[0]) UNDER the object's (lfbs[1]):
// the object plane's index 0 is transparent already (palette.fixed), so FRESCO
// composites the glow behind the crisp object with no CPU blend, and the HUD
// text stays on the object plane, never blurred. The cost is one enabled plane
// (~0.59 Mc, CLAUDE.md "Board speed"), paid only while the blur is on: OFF
// disables the plane and the frame is the old cart's.
//
// The palette in indexed mode: the blur plane's palette is ONE brightness
// ramp, index i = i/255 of a teal-white glow, so averaging two indices is
// averaging two brightnesses (avg8 on the bytes is exact). The object's own
// colours go in through a 256-entry LUT, palette index -> luma, rebuilt when
// the mode's palette changes. The glow is therefore one tint whatever the
// mode (colour is dropped on purpose); the colour stays on the crisp object.
// --------------------------------------------------------------------------
const std = @import("std");
const zg = @import("zigos");
const fx = @import("fixed3d.zig");
const blur = @import("blur.zig");
const blurtc = @import("blurtc.zig");
const zmx = @import("rom_sdk").zmx;

/// ZM-X on the board, rom.wasm's twin in the browser: the same integers.
pub const Ops = struct {
    const DIMS: u32 = (blur.LOGW - 3) | @as(u32, blur.LOGH - 3) << 3; // zmx.texDims(8, 7)
    pub inline fn avg8(a: u32, b: u32) u32 {
        return zmx.zmAvg8(a, b);
    }
    pub inline fn tex2d(u: u32, v: u32) u32 {
        return zmx.zmTex2d(u, v, DIMS);
    }
    pub inline fn mulsh16(a: i32, b: i32) i32 {
        return zmx.zmMulsh16(a, b);
    }
};
const K = blur.Kernel(Ops);

pub const TC_PLANE = blurtc.PLANE; // the TC glow, above the object's plane 1
pub const Mode = enum(u8) { off, feedback, multipass, tc_feedback, tc_multipass };
pub const MODE_NAMES = [_][]const u8{ "OFF", "FEEDBACK", "MULTIPASS", "TC FEEDBACK", "TC MULTIPASS" };
pub const Where = enum(u8) { screen, object, light };
pub const WHERE_NAMES = [_][]const u8{ "SCREEN", "OBJECT", "LIGHT" };
const LIGHT_STEP = fx.angle(0.045);
const MID = blur.clampCentre(80, 50); // the screen's centre in the layer

pub const Ctl = struct {
    mode: Mode = .off,
    where: Where = .screen,
    level: u8 = 1,
    light: fx.Angle = 0,
    lut: [256]u8 = [_]u8{0} ** 256,
    n: []u32 = &.{}, // the frame's brightness layer
    a: []u32 = &.{}, // FEEDBACK's history / MULTIPASS's ping-pong
    b: []u32 = &.{},
    tc: blurtc.Tc = .{},

    pub fn init(self: *Ctl, back: *zg.LogicalFB) void {
        self.* = .{};
        self.n = zg.mem.mustAlloc(u32, blur.BYTES / 4);
        self.a = zg.mem.mustAlloc(u32, blur.BYTES / 4);
        self.b = zg.mem.mustAlloc(u32, blur.BYTES / 4);
        back.is_enabled = false;
        back.setPaletteEntry(0, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
        for (1..256) |i| {
            const v: u32 = @intCast(i);
            back.setPaletteEntry(@intCast(i), .{ .r = @intCast(v * v / 255), .g = @intCast(@min(v * 3 / 2, 255)), .b = @intCast(@min(v * 7 / 4, 255)), .a = 255 });
        }
    }

    /// Palette index -> brightness from the object plane's palette (transparent = 0).
    pub fn lumaTable(self: *Ctl, front: *zg.LogicalFB) void {
        for (0..256) |i| {
            const c = front.getPaletteEntry(@intCast(i));
            const y: u32 = (@as(u32, c.r) * 77 + @as(u32, c.g) * 150 + @as(u32, c.b) * 29) >> 8;
            self.lut[i] = if (c.a == 0) 0 else @intCast(@max(y, 1));
        }
        self.tc.colourTable(front);
    }

    /// B: the next mode; the TC ones only where the machine can ADD a plane. `tcp` is the TC glow plane.
    pub fn cycleMode(self: *Ctl, back: *zg.LogicalFB, tcp: *zg.LogicalFB) void {
        const was_tc = self.isTc();
        const count: u8 = if (blurtc.Tc.available()) MODE_NAMES.len else @intFromEnum(Mode.tc_feedback);
        self.mode = @enumFromInt((@intFromEnum(self.mode) + 1) % count);
        if (was_tc or self.isTc()) self.tc.enable(tcp, self.isTc());
        @memset(self.n, 0);
        @memset(self.a, 0);
        @memset(self.b, 0);
        @memset(back.fb[0 .. @as(usize, back.stride) * back.fb_h], 0);
        back.is_enabled = self.mode == .feedback or self.mode == .multipass;
    }

    pub fn isTc(self: *const Ctl) bool {
        return self.mode == .tc_feedback or self.mode == .tc_multipass;
    }

    pub fn cycleWhere(self: *Ctl) void {
        self.where = @enumFromInt((@intFromEnum(self.where) + 1) % WHERE_NAMES.len);
    }

    pub fn cycleLevel(self: *Ctl) void {
        self.level = (self.level + 1) % blur.LEVELS;
    }

    /// The centre for this frame, in the layer's pixels; `box` is the object's screen box.
    pub fn centre(self: *Ctl, box: [4]i32) blur.Centre {
        switch (self.where) {
            .screen => return MID,
            .object => return if (box[2] < box[0]) MID else blur.clampCentre(@divFloor(box[0] + box[2], 4), @divFloor(box[1] + box[3], 4)),
            .light => {
                self.light +%= LIGHT_STEP;
                const x = 80 + ((fx.cos16(self.light) * 52) >> 16);
                const y = 50 + ((fx.sin16(self.light) * 30) >> 16);
                return blur.clampCentre(x, y);
            },
        }
    }

    pub fn status(self: *const Ctl, buf: []u8) []const u8 {
        if (self.mode == .off) return "BLUR OFF";
        return std.fmt.bufPrint(buf, "{s} {s} S{}", .{ MODE_NAMES[@intFromEnum(self.mode)], WHERE_NAMES[@intFromEnum(self.where)], self.level + 1 }) catch "";
    }

    /// One frame: the object plane in, the glow plane out. Call after the object is drawn.
    pub fn run(self: *Ctl, front: *zg.LogicalFB, back: *zg.LogicalFB, box: [4]i32) void {
        if (self.mode == .off) return;
        const c = self.centre(box);
        if (self.isTc()) return self.tc.run(front, &self.lut, self.mode == .tc_feedback, self.level, c);
        blur.down(asBytes(self.n), front.fb, front.stride, &self.lut);
        const n = asBytes(self.n);
        var out: []u32 = undefined;
        if (self.mode == .feedback) {
            K.pass(self.b, self.n, asBytes(self.a), blur.FEEDBACK[self.level], c);
            const t = self.a;
            self.a = self.b;
            self.b = t;
            out = self.a;
        } else {
            const l = blur.LADDER[self.level];
            K.pass(self.b, self.n, n, l[0], c);
            K.pass(self.a, self.b, asBytes(self.b), l[1], c);
            K.pass(self.b, self.a, asBytes(self.a), l[2], c);
            out = self.b;
        }
        blur.up(back.fb, back.stride, out);
    }
};

fn asBytes(w: []u32) []u8 {
    return @as([*]u8, @ptrCast(w.ptr))[0 .. w.len * 4];
}
