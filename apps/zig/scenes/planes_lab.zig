// --------------------------------------------------------------------------
// PLANES LAB (cart 170, R100): what each enabled FRESCO plane costs. Matt, 29 Nov: "we need a
// proper test cart to add planes and see the impact". On KESTREL every ENABLED plane costs ~0.59 Mc
// of compositing (CLAUDE.md "Board speed"): this cart sets up exactly the planes asked for and
// nothing else, so glass's figures (F11 fps, Shift+F11 the budget page: C cart, F FRESCO, H
// handlers) can be read per configuration. The keys are planes_lab/menu.zig's:
//   arrows      Up / Down pick a field, Left / Right change it (a joystick does the same)
//   0-4 / n     the enabled planes (0..n-1)      u i o p  plane 0..3's kind: NORM OVER TC TCF
//   d           redraw STATIC / FULL / BAND      b        the band's lines (8 .. 100)
//   r           raster OFF / COPPER / HBL        c / x    CPU busy loop up / down
//   F1-F4 / l   the presets ADD GLOW, SUB SHADOW, MUL TINT, TC KEY (menu.zig)
//   h           the HUD                          g        the defaults        Escape  leave
//   e t y j     plane 0..3's blend mode (ALPHA ADD SUB MUL)   k  the true-colour key (HW 1.22.0)
// Each plane draws diagonal stripes (planes_lab/pattern.zig), a band of its own and transparent
// gaps, so all four 8-bit planes show; the raster is a bar on the paper of the lowest 8-bit
// plane. All integer: the tables are built at init, a frame copies table rows.
// --------------------------------------------------------------------------
const std = @import("std");
const zg = @import("zigos");
const cfg = @import("planes_lab/config.zig");
const menu = @import("planes_lab/menu.zig");
const pat = @import("planes_lab/pattern.zig");
const planes = @import("planes_lab/planes.zig");
const hud = @import("planes_lab/hud.zig");
const scenes = @import("planes_lab/scenes.zig");
const ZigOS = zg.ZigOS;

extern fn hostMicros() u32;
const K_ESC: u32 = 0xE012; // demo_main.zig's code for Escape
const WINDOW = 30; // frames averaged a HUD refresh
pub var break_static = false; // planes_lab_check.mjs --break static: a STATIC plane redrawn every frame

pub const Demo = struct {
    os: *ZigOS,
    c: cfg.Config = .{},
    want: ?cfg.Config = null, // a change asked for, built at the next update
    pls: [cfg.NB_PLANES]planes.Plane = .{planes.Plane{}} ** cfg.NB_PLANES,
    t: planes.Tables = undefined,
    sel: menu.Field = .planes,
    fc: u32 = 0,
    band_y: usize = 0,
    msg: [hud.COLS]u8 align(4) = undefined,
    msg_frames: u32 = 0,
    shown: hud.Text align(4) = undefined, // word-aligned: the line compares read words (a misaligned one traps on ZIGGY)
    text: hud.Text align(4) = undefined,
    stats: hud.Stats = .{},
    sums: hud.Stats = .{},
    t0: u32 = 0,
    last_t0: u32 = 0,
    load_acc: u32 = 1,
    rebuilt: bool = true,
    wants_quit: bool = false,

    pub fn init(self: *Demo, os: *ZigOS) void {
        self.* = .{ .os = os };
        for (0..cfg.NB_PLANES) |p| {
            self.t.t8[p] = zg.mem.mustAlloc(u8, pat.PERIOD * pat.W);
            self.t.t16[p] = zg.mem.mustAlloc(u16, pat.PERIOD * pat.W);
            pat.fill8(p, self.t.t8[p]);
            pat.fill16(p, self.t.t16[p], null);
        }
        self.apply(self.c);
    }

    /// Digits 1-7 from the hosts (mode = digit - 1): 1..4 enabled planes.
    pub fn setShadeMode(self: *Demo, mode: u32) void {
        if (mode < cfg.NB_PLANES) self.ask(menu.key(self.c, '1' + mode).?);
    }

    pub fn key(self: *Demo, cp: u32) void {
        switch (cp) {
            K_ESC => self.wants_quit = true,
            '"' => break_static = true,
            '\'' => planes.break_hbl = true,
            else => if (menu.key(self.c, cp)) |c| self.ask(c),
        }
    }

    // 0 up, 1 down: the field; 2 left, 3 right: its value.
    pub fn input(self: *Demo, dir: u8) void {
        switch (dir) {
            0, 1 => self.sel = menu.move(self.sel, dir),
            2, 3 => self.ask(menu.change(self.c, self.sel, if (dir == 2) -1 else 1)),
            else => {},
        }
    }

    fn ask(self: *Demo, new: cfg.Config) void {
        var c = new;
        if (c.scene == self.c.scene and c.scene != .none and !c.keepsScene(self.c)) c.scene = .none; // the picture belongs to its layout
        if (c.fits()) {
            self.want = c;
            return;
        }
        @memset(&self.msg, ' ');
        _ = std.fmt.bufPrint(&self.msg, "REFUSED: NEEDS {d}K VRAM OF {d}K", .{ c.vramBytes() / 1024, cfg.VRAM_BYTES / 1024 }) catch {};
        self.msg_frames = 180;
    }

    // A clean machine and this configuration's planes, drawn once at phase 0.
    fn apply(self: *Demo, c: cfg.Config) void {
        // the true-colour tables in the key's colour or not (init filled them unkeyed)
        if (c.key != self.c.key) for (0..cfg.NB_PLANES) |p| pat.fill16(p, self.t.t16[p], if (c.key) cfg.TC_KEY else null);
        self.c = c;
        planes.build(self.os, c, &self.pls);
        if (c.rasterPlane()) |p| planes.raster(p, self.fc);
        if (c.scene != .none) scenes.paint(self.os, c, &self.pls) else for (0..c.n) |p| planes.draw(self.os, &self.t, &self.pls, p, 0, self.pls[p].kind.height(), 0);
        self.band_y = 0;
        self.rebuilt = true;
    }

    pub fn update(self: *Demo, os: *ZigOS, dt: f32) void {
        _ = os;
        _ = dt;
        const now = hostMicros();
        self.sums.period_us +%= now -% self.last_t0;
        self.last_t0 = now;
        self.t0 = now;
        self.fc +%= 1;
        if (self.want) |c| {
            self.want = null;
            self.apply(c);
        }
        if (self.msg_frames > 0) self.msg_frames -= 1;
        const l0 = hostMicros();
        var x = self.load_acc;
        for (0..self.c.load()) |_| x = x *% 1664525 +% 1013904223;
        std.mem.doNotOptimizeAway(x);
        self.load_acc = x;
        self.sums.load_us +%= hostMicros() -% l0;
    }

    pub fn render(self: *Demo, os: *ZigOS, dt: f32) void {
        _ = dt;
        if (self.c.rasterPlane()) |p| planes.raster(p, self.fc);
        const redraw: cfg.Redraw = if (self.c.scene != .none) .static else if (break_static and self.c.redraw == .static) .full else self.c.redraw;
        for (0..self.c.n) |p| switch (redraw) {
            .static => {},
            .full => planes.draw(os, &self.t, &self.pls, p, 0, self.pls[p].kind.height(), self.fc),
            .band => planes.draw(os, &self.t, &self.pls, p, self.band_y, self.c.band(), self.fc),
        };
        if (redraw == .band) self.band_y = (self.band_y + self.c.band()) % 280;
        self.hudFrame(os);
        self.sums.cart_us +%= hostMicros() -% self.t0;
    }

    fn hudFrame(self: *Demo, os: *ZigOS) void {
        if (self.fc % WINDOW == 0) {
            self.stats = .{ .cart_us = self.sums.cart_us / WINDOW, .period_us = self.sums.period_us / WINDOW, .load_us = self.sums.load_us / WINDOW };
            self.sums = .{};
        }
        const top = self.c.top() orelse return;
        if (!self.c.hud) return;
        const live = if (self.c.rasterPlane()) |p| planes.listLive(os, p) else false;
        const msg: []const u8 = if (self.msg_frames > 0) &self.msg else "";
        hud.compose(&self.text, self.c, self.stats, self.sel, live, msg);
        hud.flush(os, &self.pls[top], top, &self.text, &self.shown, self.rebuilt);
        self.rebuilt = false;
    }
};
