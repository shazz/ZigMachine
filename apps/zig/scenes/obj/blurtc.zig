// --------------------------------------------------------------------------
// OBJ demo: the TRUE-COLOUR radial blur's plane and state (kernel: blur565.zig; the 8-bit one is
// blurctl.zig, which calls this for the two TC modes).
//
// The glow is a true-colour plane (zg.tc, RGB565 320 x 200) ABOVE the object's, in FRESCO's ADD
// blend mode: black adds nothing, so the object stays as drawn and every ray is added to it
// (light rays), instead of sitting behind it. It needs the machine's blend modes (caps
// fresco_blend: the browser, PEREGRINE): without them the plane would be opaque and hide the
// object, so `available()` is false and B skips the TC modes. Not ALPHA, on purpose: the HUD text
// and the object's own colours are on the object's plane and are never touched by it.
//
// The plane is built ONCE (a true-colour plane takes VRAM that is never given back) at the first TC
// mode, with its three 64 KB layers, then only enabled / disabled. The object's colours go in
// directly: a 256-entry palette index -> RGB565 table, rebuilt with the luma one (no ramp palette).
// --------------------------------------------------------------------------
const zg = @import("zigos");
const blur = @import("blur.zig");
const k565 = @import("blur565.zig");
const zmx = @import("rom_sdk").zmx;

pub const PLANE = 2;

/// ZM-X on the board (v3 for the 565 ops), rom.wasm's twins in the browser: the same integers.
pub const Ops = struct {
    const DIMS: u32 = (blur.LOGW - 3) | @as(u32, blur.LOGH - 3) << 3; // zmx.texDims(8, 7)
    pub inline fn avg565(a: u32, b: u32) u32 {
        return zmx.zmAvg565(a, b);
    }
    pub inline fn add565s(a: u32, b: u32) u32 {
        return zmx.zmAdd565s(a, b);
    }
    pub inline fn scale565(a: u32, s: u32) u32 {
        return zmx.zmScale565(a, s);
    }
    pub inline fn tex2d(u: u32, v: u32) u32 {
        return zmx.zmTex2d(u, v, DIMS);
    }
    pub inline fn mulsh16(a: i32, b: i32) i32 {
        return zmx.zmMulsh16(a, b);
    }
};
const K = k565.Kernel(Ops);

pub const Tc = struct {
    ready: bool = false,
    fb: zg.tc.Fb = undefined,
    col: [256]u16 = [_]u16{0} ** 256,
    n: []u32 = &.{}, // the frame's layer
    a: []u32 = &.{}, // FEEDBACK's history / MULTIPASS's ping-pong
    b: []u32 = &.{},

    /// The machine can ADD a plane (else the TC modes are not offered).
    pub fn available() bool {
        return zg.caps.has(.fresco_blend);
    }

    /// Palette index -> RGB565 of the object plane's palette (transparent = black).
    pub fn colourTable(self: *Tc, front: *zg.LogicalFB) void {
        for (0..256) |i| {
            const c = front.getPaletteEntry(@intCast(i));
            self.col[i] = if (c.a == 0) 0 else zg.tc.rgb565(c.r, c.g, c.b);
        }
    }

    /// Turn the TC plane on (building it the first time) or off, with the layers and the plane empty.
    pub fn enable(self: *Tc, plane: *zg.LogicalFB, on: bool) void {
        if (on and !self.ready) {
            self.fb = plane.setTruecolorPlane(.window);
            plane.setBlendMode(.add);
            self.n = zg.mem.mustAlloc(u32, k565.WORD_COUNT);
            self.a = zg.mem.mustAlloc(u32, k565.WORD_COUNT);
            self.b = zg.mem.mustAlloc(u32, k565.WORD_COUNT);
            self.ready = true;
        }
        if (!self.ready) return;
        @memset(self.n, 0);
        @memset(self.a, 0);
        @memset(self.b, 0);
        self.fb.fill(0);
        plane.is_enabled = on;
    }

    /// One frame: the object plane in, the glow plane out. `feedback` picks the loop, else the ladder.
    pub fn run(self: *Tc, front: *zg.LogicalFB, luma: *const [256]u8, feedback: bool, level: u8, c: blur.Centre) void {
        k565.down(self.n, front.fb, front.stride, luma, &self.col);
        var out: []u32 = undefined;
        if (feedback) {
            K.pass(self.b, self.n, asPixels(self.a), blur.FEEDBACK[level], c, k565.TAIL_FEEDBACK);
            const t = self.a;
            self.a = self.b;
            self.b = t;
            out = self.a;
        } else {
            const l = blur.LADDER[level];
            K.pass(self.b, self.n, asPixels(self.n), l[0], c, k565.TAIL_MULTIPASS);
            K.pass(self.a, self.b, asPixels(self.b), l[1], c, k565.TAIL_MULTIPASS);
            K.pass(self.b, self.a, asPixels(self.a), l[2], c, k565.TAIL_MULTIPASS);
            out = self.b;
        }
        K.up(@ptrCast(self.fb.pixels), @as(usize, self.fb.stride) * 2, out, k565.GAIN);
    }
};

fn asPixels(w: []u32) []u16 {
    return @as([*]u16, @ptrCast(w.ptr))[0 .. w.len * 2];
}
