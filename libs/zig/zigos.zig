// --------------------------------------------------------------------------
// ZigOS — the OPEN OS/library layer, built ON TOP of the sealed machine via
// sdk/hardware.zig (memory-mapped ABI).
//
// The public API (Color, Resolution, LogicalFB, ZigOS, RenderTarget) is
// UNCHANGED from the pre-seal version, so existing effects and scenes compile
// as-is. What changed is the *backing store*: LogicalFB.fb / .palette, the
// physical framebuffer, and the video registers now live in the shared video
// hardware region owned by machine-video.wasm, instead of in ZigOS's own struct.
// HBL handlers stay Zig function pointers here; the machine reaches them only
// through integer ids via dispatchHBL().
// --------------------------------------------------------------------------
const std = @import("std");
const hw = @import("hardware"); // sealed video ABI header (named module)
const chisel = @import("chisel.zig");
const vram_pool = @import("vram_pool.zig");

// --------------------------------------------------------------------------
// Re-exports so scenes (in the separate `apps` module) can reach the whole open
// library through a single `@import("zigos")`, without relative paths escaping
// their module. Audio players are intentionally NOT re-exported here — they pull
// the audio chip ABI and belong only to the demo-audio build.
// --------------------------------------------------------------------------
pub const Console = @import("utils/debug.zig").Console;
pub const libm_f32 = @import("libm_f32.zig"); // pure-f32 sinf/cosf (demo_main exports them)
pub const Starfield3D = @import("effects/starfield_3D.zig").Starfield3D;
pub const Boot = @import("effects/boot.zig").Boot;
pub const parallax = @import("effects/parallax.zig"); // Parallax(n) + Layer
pub const tilemap = @import("effects/tilemap.zig"); // TileSheet + Layer
pub const scrolltext2 = @import("effects/scrolltext2.zig"); // stride-agnostic scrolltext
pub const charpanel = @import("effects/charpanel.zig"); // self-writing character panel
pub const blit = @import("effects/blit.zig"); // clipped signed blits: Dst/Image/Ink
pub const palette = @import("effects/palette.zig"); // scale colours from a base palette (fades)
pub const scrollring = @import("effects/scrollring.zig"); // CODEF letter-ring scroller state
pub const pathchain = @import("effects/pathchain.zig"); // sprites trailing each other along one ripped path
/// STE line lists as a copper list (HW 1.10.0): per line a source address, HSCROLL and colour 0.
pub const linelist = struct {
    const m = @import("effects/linelist.zig");
    pub const Line = m.Line;
    pub const Options = m.Options;
    pub const words = m.words;
    pub const build = m.LineList(hw.REG_HSCROLL).build;

    /// The list buffer for `rows` lines on `fb`, published, with no HBL handler; with `flicker`
    /// the plane's HBL position is the magic column, so the list's FLICK opens the borders.
    /// Null when VRAM is full. Build into it every frame (build), after the scene's drawing.
    pub fn install(fb: *LogicalFB, rows: usize, flicker: bool) ?[]u32 {
        fb.clearFrameBufferHBLHandler();
        const l = fb.copperList(words(rows)) orelse return null;
        writeU16(hw.REG_FB_HBL_POS + @as(usize, fb.id) * 2, if (flicker) OVERSCAN_MAGIC_X else 0);
        return l;
    }
};
pub const wave = @import("effects/wave.zig"); // CODEF FX.siny: SineSum + column-shifted strip blit
pub const fixtrig = @import("effects/fixtrig.zig"); // integer sine table + u32 angles: trig with no float
pub const spans = @import("effects/spans.zig"); // comptime ink runs of a sparse overlay
pub const zig3d = @import("effects/zig3d.zig"); // CODEF codef3D (three.js r49 canvas faces), replayed exactly
pub const zig3d_fixed = @import("effects/zig3d_fixed.zig"); // zig3d's projector in integers: per-frame 3D with no soft-float
pub const canvas_poly = @import("effects/canvas_poly.zig"); // a doubled canvas's path fill, shown halved
pub const canvas_poly_fixed = @import("effects/canvas_poly_fixed.zig"); // canvas_poly in integers, exact for zig3d_fixed's fixed-point paths
pub const colour_bank = @import("effects/colour_bank.zig"); // per-frame RGB -> palette entry allocation
pub const ballfield = @import("effects/ballfield.zig"); // CODEF ballfield: 3D ball bobs flying at the viewer
pub const chrome_draw = @import("effects/chrome_draw.zig"); // Chrome's drawImage (of a part) at a fractional y: taps, mix, srcOver
pub const spanfont = @import("effects/spanfont.zig"); // big 1-bit font as ink runs, sampled at half resolution
const glyph_line = @import("effects/glyph_line.zig");
pub const linepal = @import("effects/linepal.zig"); // rgb(); LinePalette below
pub const tc = @import("truecolor.zig"); // HW 1.15.0 RGB565 planes: Fb, rgb565 (LogicalFB.setTruecolorPlane)
pub const astro = @import("astro.zig"); // HW 1.18.0 SPIKE: ASTROLABE, f64 and batches on the ARM (docs/hardware/studies/ARM_FPU_COPROC.md)
pub const blend = @import("blend.zig"); // HW 1.22.0: blend modes (ADD / SUB / MUL a plane) + the true-colour key (caps fresco_blend)
pub const caps = @import("caps.zig"); // HW 1.19.0: the capability word, which optional units exist (docs/hardware/ABI_RULES.md)
pub const vu = @import("vu_job.zig"); // table 1.31: jobs for PEREGRINE's VU1 (caps bit 9), served by the cart where there is none
/// Up to `n` palette entries per visible line, allocated per pixel colour, replayed by an HBL.
pub fn LinePalette(comptime n: usize) type {
    return linepal.LinePalette(LogicalFB, ZigOS, .{ .rows = HEIGHT, .visible_top = VERTICAL_BORDERS_HEIGHT }, n);
}
// per-line palette tables, one HBL per plane, always-physical rows
pub const copper = @import("effects/copper.zig").Copper(LogicalFB, ZigOS, .{
    .nb_planes = NB_PLANES,
    .rows = PHYSICAL_HEIGHT,
    .visible_top = VERTICAL_BORDERS_HEIGHT,
    .visible_rows = HEIGHT,
    .magic_x = OVERSCAN_MAGIC_X,
});

// Mid-line colour-0 writes (HW 1.6.0 BEAM), queued from the global HBL handler.
pub const beam = @import("effects/beam.zig").Beam(BeamRegs, .{
    .count = hw.REG_BEAM_COUNT,
    .dropped = hw.REG_BEAM_DROPPED,
    .table = hw.OFF_BEAM_TABLE,
    .max = hw.BEAM_MAX,
});
const BeamRegs = struct {
    pub const r16 = readU16;
    pub const w16 = writeU16;
    pub const r32 = readU32;
    pub const w32 = writeU32;
};

// Overscan HBL handlers for LogicalFB.openBorders(). On an overscan plane the
// line is PHYSICAL 0..279; the visible band is VERTICAL_BORDERS_HEIGHT..+HEIGHT.
pub fn flickerAllHbl(fb: *LogicalFB, _: *ZigOS, _: u16, _: u16) void {
    fb.flickerBorder();
}
fn flickerBandsHbl(fb: *LogicalFB, _: *ZigOS, line: u16, _: u16) void {
    if (line < VERTICAL_BORDERS_HEIGHT or line >= VERTICAL_BORDERS_HEIGHT + HEIGHT) fb.flickerBorder();
}
pub const convertU8ArraytoColors = @import("utils/loaders.zig").convertU8ArraytoColors;
pub const readU16Array = @import("utils/loaders.zig").readU16Array;
pub const readI16Array = @import("utils/loaders.zig").readI16Array;
pub const Blitter = @import("blitter.zig").Blitter;
pub const chisel_async = @import("chisel_async.zig"); // KESTREL: hwBlit returns before CHISEL ends (opt-in)
pub const blit_queue = @import("blit_queue.zig"); // HW 1.11.0 QUEUE: many small blitter ops for one hwBlit
pub const chisel_v2 = @import("chisel_v2.zig"); // HW 1.11.0: AFFINE spans, MAP, mirrored bobs, area fill, collision
pub const chisel_poly = @import("chisel_poly.zig"); // HW 1.21.0: POLY, convex polygons scan-converted in CHISEL (caps chisel_poly)
pub const chisel_copy = @import("chisel_copy.zig"); // a copy into VRAM: the CPU below 8 KB, CHISEL above
pub const BlitVec2 = @import("blitter.zig").Vec2;
pub const Minterm = @import("blitter.zig").Minterm;
pub const obj = @import("utils/obj_loader.zig");
// GEM desktop + GUI toolkit moved to the ROM (rom/gem/); apps reach them via
// @import("rom"), keeping the machine < libs < ROM < apps layering clean.
pub const za = @import("utils/zalgebra.zig"); // vector/matrix math (Vec2/3/4, Mat4, perspective/camera/screen)

// Migrated-scenes re-exports (added for apps/scenes/* pre-reorg-import migration).
pub const Scrolltext = @import("effects/scrolltext.zig").Scrolltext;
pub const Background = @import("effects/background.zig").Background;
pub const Sprite = @import("effects/sprite.zig").Sprite;
pub const Bobs = @import("effects/bobs.zig").Bobs;
pub const Text = @import("effects/text.zig").Text;
pub const Starfield = @import("effects/starfield.zig").Starfield;
pub const StarfieldDirection = @import("effects/starfield.zig").StarfieldDirection;
pub const Dots3D = @import("effects/dots3d.zig").Dots3D;
pub const shapes = @import("effects/shapes.zig");
pub const wireframe = @import("effects/wireframe.zig").With(za); // 3D line objects from a .obj (obj.parseWire)
pub const Mandelbrot = @import("effects/mandelbrot.zig").Mandelbrot;

// --------------------------------------------------------------------------
// Enum
// --------------------------------------------------------------------------
pub const Resolution = enum { truecolor, planes, medium };

// --------------------------------------------------------------------------
// Constants (re-exported from the SDK header so scenes keep their import paths)
// --------------------------------------------------------------------------
pub const PHYSICAL_WIDTH: u16 = hw.PHYSICAL_WIDTH;
pub const PHYSICAL_HEIGHT: u16 = hw.PHYSICAL_HEIGHT;
pub const RASTER_WIDTH: u16 = hw.RASTER_WIDTH;
pub const RASTER_HEIGHT: u16 = hw.RASTER_HEIGHT;
pub const MEDIUM_WIDTH: u16 = hw.MEDIUM_WIDTH;
pub const MEDIUM_HEIGHT: u16 = hw.MEDIUM_HEIGHT;
pub const WIDTH: u16 = hw.WIDTH;
pub const HEIGHT: u16 = hw.HEIGHT;
pub const OVERSCAN_MAGIC_X: u16 = hw.OVERSCAN_MAGIC_X; // register the overscan HBL here
pub const OVERSCAN_X_TOL: u16 = hw.OVERSCAN_X_TOL;
pub const NB_PLANES: u8 = hw.NB_PLANES;
// The VRAM pool and what a plane costs in it. vramAlloc() traps when the pool is
// full (vram_pool.zig: it used to bump past the end into the physical framebuffer),
// so a scene that allocates a big backing buffer should still bound-check its total
// at comptime, and it needs these numbers to do that without hardcoding the memory map.
pub const VRAM_BYTES: usize = hw.VRAM_BYTES;
pub const NORMAL_FB_BYTES: usize = hw.NORMAL_FB_BYTES;
pub const OVERSCAN_FB_BYTES: usize = hw.FULLSCREEN_FB_BYTES; // one 400x280 plane
pub const HORIZONTAL_BORDERS_WIDTH: u16 = hw.HORIZONTAL_BORDERS_WIDTH;
pub const VERTICAL_BORDERS_HEIGHT: u16 = hw.VERTICAL_BORDERS_HEIGHT;
pub const SCOPE_LEN: usize = 128; // per-channel audio scope length (matches audio engine)

const SYSTEM_FONT = @embedFile("assets/fonts/system_font_atari_1bit.raw");
const SYSTEM_FONT_WIDTH = 8;
const SYSTEM_FONT_HEIGHT = 8;

// The authentic ST 6x6 system font (used for icon labels, like GEM).
const SYSTEM_FONT_6 = @embedFile("assets/fonts/system_font_atari_6x6.raw");
pub const SMALL_FONT_WIDTH = 6;
pub const SMALL_FONT_HEIGHT = 6;

// --------------------------------------------------------------------------
// Video hardware base — discovered from the sealed machine at init, then used
// to compute all framebuffer/palette/register addresses in shared memory.
// --------------------------------------------------------------------------
var g_base: usize = 0;

// VRAM pool bump allocator (Option B, pay-per-use): a normal plane costs 64000,
// a fullscreen plane 112000. `vram_top` is a byte offset from the region base.
var vram_top: usize = 0;

const VRAM_END: usize = hw.OFF_VRAM + VRAM_BYTES; // the PFB starts here
// A plane's buffer: one that does not fit is a scene bug, so it traps (loud) instead of
// drawing over the PFB (silent). vramTry is the asking form.
fn vramAlloc(bytes: usize) usize {
    return vram_pool.alloc(&vram_top, VRAM_END, bytes, 4) orelse @panic("VRAM pool exhausted");
}
fn vramTry(bytes: usize, alignment: usize) ?usize {
    return vram_pool.alloc(&vram_top, VRAM_END, bytes, alignment);
}

/// Words in VRAM for a copper list's PALREF tables (HW 1.9.0, machine/copper.zig): `off` is the
/// region offset a PALREF names. Null when the pool has no room (the caller keeps its handler).
pub const VramWords = struct { words: []u32, off: u32 };
pub fn vramWords(n: usize) ?VramWords {
    const off = vramTry(n * 4, 4) orelse return null;
    return .{ .words = @as([*]u32, @ptrFromInt(g_base + off))[0..n], .off = @intCast(off) };
}

/// A second desk buffer from the VRAM pool (64-aligned, cleared), for a cart that draws whole
/// frames and flips plane 0's FB_BASE between it and setDeskPlane's (the board scans plane 0 out
/// live in the desk and latches FB_BASE at the VBL: docs/os/GEM_DESK_MODE.md §3). A region offset,
/// null when the pool has no room. Each call allocates: the cart keeps the one it got.
pub fn deskBuffer() ?usize {
    const off = vramTry(hw.DESK_FB_BYTES, 64) orelse return null;
    @memset(@as([*]u8, @ptrFromInt(g_base + off))[0..hw.DESK_FB_BYTES], 0);
    return off;
}

/// A second true-colour buffer from the VRAM pool (draw the next frame there, then
/// LogicalFB.showTruecolor); null when the pool has no room.
pub fn truecolorBuffer(size: tc.Size) ?tc.Fb {
    const w = vramWords(tc.bytes(size) / 4) orelse return null;
    return tc.view(@ptrCast(w.words.ptr), size);
}

inline fn writeU8(off: usize, v: u8) void {
    @as(*u8, @ptrFromInt(g_base + off)).* = v;
}
inline fn writeU16(off: usize, v: u16) void {
    std.mem.writeInt(u16, @as(*[2]u8, @ptrFromInt(g_base + off)), v, .little);
}
inline fn writeU32(off: usize, v: u32) void {
    std.mem.writeInt(u32, @as(*[4]u8, @ptrFromInt(g_base + off)), v, .little);
}
inline fn readU16(off: usize) u16 {
    return std.mem.readInt(u16, @as(*[2]u8, @ptrFromInt(g_base + off)), .little);
}
inline fn readU32(off: usize) u32 {
    return std.mem.readInt(u32, @as(*[4]u8, @ptrFromInt(g_base + off)), .little);
}

// --- Host song bridge ------------------------------------------------------
// Scenes request a tune BY NAME (a path under site/music/) so the host stays
// generic — no per-scene playlist baked into the loader. The host polls
// takeSongRequest() and, when set, plays the file at songName* by extension.
var g_song_name: [64]u8 = [_]u8{0} ** 64;
var g_song_len: usize = 0;
var g_song_pending: bool = false;
var g_song_tune: u8 = 0;

pub fn requestSong(name: []const u8) void {
    requestSongTune(name, 0);
}

/// The reserved song name that asks the host to STOP whatever is playing (it
/// resets the audio players, as it does when a program ends). No file may use it.
pub const SONG_STOP = "none";

/// Silence the current tune, e.g. for a loader panel that plays no music.
pub fn stopSong() void {
    requestSong(SONG_STOP);
}

/// Same, for a multi-subtune image: `tune` counts from 1, and 0 means "the
/// image's own default". An SNDH can hold many songs (Leavin Teramis holds 11)
/// and the file name alone cannot say which one a screen wants.
pub fn requestSongTune(name: []const u8, tune: u8) void {
    const n = @min(name.len, g_song_name.len);
    @memcpy(g_song_name[0..n], name[0..n]);
    g_song_len = n;
    g_song_tune = tune;
    g_song_pending = true;
    g_sndh_calls.clear(); // this request reloads (or stops) what they would run on
}

// --- zg.sndhCall: INIT again on the RUNNING SNDH (libs/zig/sndh_call.zig) ---
const sndh_call = @import("sndh_call.zig");
var g_sndh_calls: sndh_call.Queue = .{};
comptime { // a name the song bridge takes, a call must take too
    std.debug.assert(sndh_call.NAME_MAX == g_song_name.len);
}

/// Run the playing SNDH's INIT again with d0 = `d0`, as a subroutine: no
/// reload, no chip or MFP reset, the replay clock and the timers' phase kept.
/// For a game's sound effects, which a song request (a LOAD) would cut every
/// voice for. Every call of a frame reaches the tune, in order; a song
/// request or stopSong() made after them discards them. If `name` is not the
/// image playing, the host loads it and d0 is its first INIT (unclamped).
/// False when refused (queue full at 16 a frame, or a bad name): counted in
/// sndhCallsDropped().
pub fn sndhCall(name: []const u8, d0: u16) bool {
    return g_sndh_calls.push(name, d0);
}
pub fn sndhCallsDropped() u32 {
    return g_sndh_calls.dropped;
}
/// The host's side (apps/zig/demo_main.zig exports): how many calls this
/// frame, then each one's d0 and the image's name.
pub fn takeSndhCalls() usize {
    return g_sndh_calls.take();
}
pub fn sndhCallD0(i: usize) u32 {
    return g_sndh_calls.d0At(i);
}
pub fn sndhCallNamePtr() [*]const u8 {
    return &g_sndh_calls.name;
}
pub fn sndhCallNameLen() usize {
    return g_sndh_calls.name_len;
}
// --- zg.sfxPlay / sfxStop / ymWrite: effects OVER a MOD (libs/zig/sfx_queue.zig) ---
const sfx_queue = @import("sfx_queue.zig");
var g_sfx: sfx_queue.Queue = .{};

/// Play `pcm` (signed 8-bit, at `rate` Hz; looped if `loop`) over the MOD
/// playing, on the song's quietest channel, at full volume. One effect at a
/// time: a new one cuts the last. `pcm` must stay where it is until the host
/// drains the frame (an @embedFile does). False when refused (queue full at
/// 32 a frame, empty or over 64 KiB, rate outside 1000..50066): counted in
/// sfxDropped(). Nothing plays when no MOD does (the audio thread counts it).
pub fn sfxPlay(pcm: []const u8, rate: u32, loop: bool) bool {
    return g_sfx.play(pcm, rate, loop);
}
/// Stop the effect (only a looped one when `loop_only`): the channel goes
/// back to the song at once. A one-shot gives it back by itself at its end.
pub fn sfxStop(loop_only: bool) bool {
    return g_sfx.stop(loop_only);
}
/// Write YM register `reg` (0..13) under a MOD, which leaves the YM idle: a
/// PSG note (an engine) over the music. Refused on the audio thread while an
/// SNDH or a YM dump drives the chip.
pub fn ymWrite(reg: u8, val: u8) bool {
    return g_sfx.ym(reg, val);
}
/// The MOD's own level: its channels at `gain` (0..1) of their volume, the
/// effect's borrowed channel untouched (it stays at full volume). Each MOD
/// load starts at 1.0, so call it after requestSong, in the same frame: it
/// applies to the song requested before it. A game's music bed under its
/// effects. False when refused (NaN, outside 0..1, the queue full): counted
/// in sfxDropped(). Ignored when no MOD plays (the audio thread counts it).
pub fn requestModVolume(gain: f32) bool {
    return g_sfx.gain(gain);
}
/// How the SNDH playing is played: 1 its own 68000 code on Musashi (as an ST),
/// 2 a native replay of a recognised driver (the same YM writes, the default),
/// 3 that native replay with its samples on a PCM channel ("HQ"). Applies to the
/// song requested before it. A tune with no native driver plays 1 whatever is
/// asked (the audio thread says so on the console). False when refused (not
/// 1..3, the queue full): counted in sfxDropped(). The board's song bridge
/// carries it to the players too (docs/hardware/FPGA_SOUND_CPU.md "Effects").
pub fn requestSndhMode(mode: u8) bool {
    return g_sfx.sndhMode(mode);
}
/// Hand the WHOLE of `pcm` (signed 8-bit, at `rate` Hz) to the audio side, which
/// plays it by itself, looped if `loop`, with nothing more from the cart: the
/// sound CPU on the board, the audio thread in the browser. It takes the stream
/// ring (audioStreamStart's), so it replaces a stream or a song playing. The
/// bytes are read WHILE it plays: keep them unchanged until sampleStop() or
/// the end. False when refused (empty, over 2 MiB, rate outside 1000..50066,
/// the queue full): counted in sfxDropped().
pub fn samplePlay(pcm: []const u8, rate: u32, loop: bool) bool {
    return g_sfx.sample(pcm, rate, loop);
}
/// What a song image handed to requestSongBytes is.
pub const SongKind = sfx_queue.SongKind;
/// Play a song image the cart holds in its OWN memory, e.g. one it read off its
/// disk through the drive (zg.disk.read), where requestSong can only name a file
/// the host fetches. `tune` counts from 1, 0 = the image's default (an XM's is
/// its start BPM, 0 = its own tempo; a .kt's the sequence row to start at). The host copies the bytes when it drains
/// the frame, then loads them exactly as a fetched .sndh / .sap / .xm / .hip / .kt / .sid / .vgm: it
/// replaces whatever plays, and stopSong() stops it. A
/// requestSong made in the same frame is applied BEFORE it. False when refused
/// (empty, over SONG_MAX, the queue full): counted in sfxDropped().
pub fn requestSongBytes(bytes: []const u8, kind: SongKind, tune: u8) bool {
    return g_sfx.song(bytes, kind, tune);
}
/// Stop the sample samplePlay started (nothing when none plays).
pub fn sampleStop() bool {
    return g_sfx.sampleStop();
}
pub fn sfxDropped() u32 {
    return g_sfx.dropped;
}
/// The host's side (apps/zig/demo_main.zig exports).
pub fn takeSfx() usize {
    return g_sfx.take();
}
pub fn sfxEntriesPtr() [*]const sfx_queue.Entry {
    return &g_sfx.entries;
}

/// A ProTracker MOD started at `bpm` (32..255) instead of ProTracker's 125, for
/// a replay whose own default differs (TRSI's Falcon replay starts at 123). A
/// MOD has no subtunes, so the request's tune field carries the BPM; 0, what
/// requestSong sends, keeps 125.
pub fn requestModBpm(name: []const u8, bpm: u8) void {
    requestSongTune(name, bpm);
}
pub fn songTune() u8 {
    return g_song_tune;
}
pub fn takeSongRequest() bool {
    const p = g_song_pending;
    g_song_pending = false;
    return p;
}
pub fn songNamePtr() [*]u8 {
    return &g_song_name;
}
pub fn songNameLen() usize {
    return g_song_len;
}

// --- Disk drive (block reads) + streaming audio (docs/guide/FLOPPY_DISK.md) ----------
// The mounted disk lives in the host; these bridges let a scene STREAM a file off
// it block-by-block into RAM (never holding it whole) and feed it to the audio
// ring. Addresses passed to the host are raw wasm addresses = byte offsets into
// the shared memory buffer.
extern fn diskReadBlock(block: u32, dst_off: u32) i32; // copy one 512 B block -> dst; returns bytes read (0 = none)
extern fn hostAudioStreamStart(rate: f32) void; // begin streaming raw playback (ring in song RAM)
extern fn hostAudioFeed(ptr: u32, len: u32) void; // append signed-8-bit samples to the ring
extern fn hostAudioStreamStop() void; // silence the ring (it loops until told otherwise)

pub const DISK_BLOCK: usize = 512;

// The machine-side disk reader (FAT lookup + file streaming) built on readBlock.
pub const disk = @import("disk.zig");
pub const net = @import("net.zig"); // ZIGNIC sockets (docs/os/GEM_NET.md): the card does the networking, the cart polls
pub const bard = @import("bard.zig"); // the BARD queue (table 1.12): timed commands to the sound side, events back

// --- Cart RAM arena (HW 1.7.0): zg.mem ---------------------------------------
// malloc for a scene: zeroed buffers above the cart's high-water that cost
// nothing in the cart binary, unlike a zero-filled static (see libs/zig/mem.zig).
const HwRam = struct {
    pub fn alloc(bytes: usize, alignment: usize) usize {
        // A request past u32 still reaches the machine, so it is refused AND counted.
        const n = std.math.cast(u32, bytes) orelse std.math.maxInt(u32);
        const a = std.math.cast(u32, alignment) orelse 0;
        return hw.hwRamAlloc(n, a);
    }
    pub fn mark() usize {
        return hw.hwRamMark();
    }
    pub fn release(m: usize) void {
        hw.hwRamRelease(std.math.cast(u32, m) orelse 0);
    }
    pub fn failures() u32 {
        return hw.hwRamAllocFailures();
    }
    pub fn free() usize {
        return hw.hwRamFree();
    }
};
pub const mem = @import("mem.zig").Mem(HwRam);

// Read one 512-byte disk block into dst (>= 512 bytes). Returns bytes read.
pub fn readBlock(block: u32, dst: []u8) i32 {
    return diskReadBlock(block, @intCast(@intFromPtr(dst.ptr)));
}
// Start streaming raw audio at `rate` Hz (signed 8-bit mono), then feed() chunks.
pub fn audioStreamStart(rate: f32) void {
    hostAudioStreamStart(rate);
}
pub fn audioFeed(bytes: []const u8) void {
    hostAudioFeed(@intCast(@intFromPtr(bytes.ptr)), @intCast(bytes.len));
}
// Stop streaming. The ring is a looping channel: it replays its contents until
// the machine says stop, so this is not optional at the end of a sample.
pub fn audioStreamStop() void {
    hostAudioStreamStop();
}
// The stereo stream (table 1.27): channels 0 / 1 hard left / right, interleaved L,R feeds; and
// the stream's sample counter, mono or stereo (libs/zig/audio_stereo.zig).
const audio_stereo = @import("audio_stereo.zig");
pub const audioStreamStartStereo = audio_stereo.startStereo;
pub const audioFeedStereo = audio_stereo.feedStereo;
pub const audioStreamPlayed = audio_stereo.played;
pub const AUDIO_STREAM_RING = audio_stereo.RING;

// --- MP3 stream (system table 1.11, libs/zig/players/mp3.zig, docs/guide/ZIGOS_API.md) -------------
// The cart reads the file (KOS GEMDOS, a disk) and feeds its bytes; the sound side (BARD on the
// board, the AudioWorklet on the page) decodes them onto the four Paula channels. Flow control: the
// cart knows what it fed, mp3Status(.used) what the player took; keep fed - used <= MP3_RING.
extern fn hostMp3Ctl(op: u32, arg: u32) void;
extern fn hostMp3Feed(ptr: u32, len: u32) void;
extern fn hostMp3Status(which: u32) u32;

pub const MP3_RING: u32 = 64 * 1024; // the player's input ring (mp3.zig IN_RING)
pub const MP3_FEED_MAX: u32 = 32 * 1024; // one feed's most (mp3.zig STAGE)
pub const Mp3Op = enum(u32) { start = 0, stop = 1, pause = 2, end = 3 };
pub const Mp3Stat = enum(u32) { word = 0, used = 1, frames = 2, load = 3 };

/// start (a fresh stream: send its bytes from the file's start, ID3 tag and all), stop, pause
/// (arg 1 / 0 resumes), end (no more bytes: the last frames play out, then the state says ended).
pub fn mp3Ctl(op: Mp3Op, arg: u32) void {
    hostMp3Ctl(@intFromEnum(op), arg);
}
/// Append bytes (at most MP3_FEED_MAX a call; past a full ring they are dropped and counted).
pub fn mp3Feed(bytes: []const u8) void {
    hostMp3Feed(@intCast(@intFromPtr(bytes.ptr)), @intCast(@min(bytes.len, MP3_FEED_MAX)));
}
/// .word: bits 0-1 state (0 idle, 1 playing, 2 paused, 3 ended), bit 2 input ended, bits 4-7 rate
/// (1 32 kHz, 2 44.1, 3 48, 4 other), bit 8 stereo, 16-23 decode errors, 24-31 underruns;
/// .used: bytes the player took (total, wraps); .frames: frames decoded (1152 samples each);
/// .load: the sound CPU's load over the last second of renders, per mille of it (the board's BARD; 0 where none is measured).
/// 0 everywhere: no MP3 player on this host. The page and the board answer a frame or two late.
pub fn mp3Status(which: Mp3Stat) u32 {
    return hostMp3Status(@intFromEnum(which));
}

// --------------------------------------------------------------------------
// Structs
// --------------------------------------------------------------------------
pub const RenderBuffer = struct {
    buffer: []u8 = undefined,
    width: u16 = undefined,
    height: u16 = undefined,
};

pub const RenderTarget = union(enum) {
    fb: *LogicalFB,
    render_buffer: *RenderBuffer,

    pub fn clearFrameBuffer(self: RenderTarget, pal_entry: u8) void {
        switch (self) {
            .fb => |fb| fb.clearFrameBuffer(pal_entry),
            .render_buffer => |rbuf| @memset(rbuf.buffer, pal_entry),
        }
    }

    pub fn setPixelValue(self: RenderTarget, x: u16, y: u16, pal_entry: u8) void {
        switch (self) {
            .fb => |fb| fb.setPixelValue(x, y, pal_entry),
            .render_buffer => |rbuf| {
                if ((x < rbuf.width) and (y < rbuf.height)) {
                    const index: u32 = @as(u32, y) * @as(u32, rbuf.width) + @as(u32, x);
                    rbuf.buffer[index] = pal_entry;
                }
            },
        }
    }
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8,

    pub fn toRGBA(self: Color) u32 {
        return (@as(u32, self.a) << 24) | (@as(u32, self.b) << 16) | (@as(u32, self.g) << 8) | (@as(u32, self.r));
    }

    pub fn fromRGBA(v: u32) Color {
        return .{
            .r = @truncate(v),
            .g = @truncate(v >> 8),
            .b = @truncate(v >> 16),
            .a = @truncate(v >> 24),
        };
    }
};

// A LogicalFB is now a thin VIEW onto the shared video region: `fb` and `palette`
// point into machine-owned memory. The method surface is identical to before.
pub const LogicalFB = struct {
    fb: [*]u8 = undefined, // -> LFB(id) in shared memory (up to PHYSICAL_WIDTH*PHYSICAL_HEIGHT indices)
    palette: [*]u32 = undefined, // -> PAL(id) in shared memory (256 RGBA entries)
    // Plane geometry: NORMAL is 320×200 (visible only); a plane can opt into
    // FULLSCREEN (400×280, stride 400) so its border columns hold independent
    // content — the sanctioned Option-B overscan (no physical-framebuffer poke).
    stride: u16 = WIDTH,
    fb_w: u16 = WIDTH,
    fb_h: u16 = HEIGHT,
    back_color: u8 = 0,
    id: u8 = 0,
    fb_hbl_handler: ?*const fn (*LogicalFB, *ZigOS, u16, u16) void = null,
    fb_hbl_handler_position: u16 = 0,
    is_enabled: bool = false,
    zigos: *ZigOS = undefined,
    // This plane's copper list buffer in VRAM (copperList), and its REG_FB_COPPER value.
    copper_words: []u32 = &.{},
    copper_v: u16 = 0,
    desk_off: usize = 0, // setDeskPlane's buffer (a region offset), 0: none yet this scene

    // Point this plane's pixel view at `fb_off` (a byte offset into the region,
    // from the VRAM allocator) and publish it to the machine's FB_BASE register.
    fn bind(self: *LogicalFB, fb_off: usize) void {
        self.fb = @ptrFromInt(g_base + fb_off);
        self.palette = @ptrFromInt(g_base + hw.OFF_PAL + @as(usize, self.id) * hw.PAL_BYTES);
        writeU32(hw.REG_FB_BASE + @as(usize, self.id) * 4, @intCast(fb_off));
    }

    pub fn init(self: *LogicalFB, zigos: *ZigOS) void {
        self.stride = WIDTH;
        self.fb_w = WIDTH;
        self.fb_h = HEIGHT;
        var i: usize = 0;
        while (i < 256) : (i += 1) self.palette[i] = 0;
        self.clearFrameBuffer(0);
        self.zigos = zigos;
        self.is_enabled = false;
        self.copper_words = &.{}; // the VRAM pool was reset: no list until one is asked for
        self.desk_off = 0; // ... and no desk buffer
        writeU16(hw.REG_FB_COPPER + @as(usize, self.id) * 2, 0);
    }

    // A buffer of `words` u32 for this plane's copper list (HW 1.9.0, machine/copper.zig), in VRAM
    // and published in REG_FB_COPPER, allocated once a scene; null when VRAM is full (the caller
    // then plays its table from an HBL handler instead). No version test: the hosts do not hand a
    // cart hwVersion (it reads 0), so a 1.9.0 cart needs a 1.9.0 machine, the board's system too.
    pub fn copperList(self: *LogicalFB, words: usize) ?[]u32 {
        if (self.copper_words.len < words) {
            const off = (vram_top + 15) & ~@as(usize, 15);
            if (off + words * 4 > hw.OFF_VRAM + VRAM_BYTES) return null;
            vram_top = off + words * 4;
            self.copper_words = @as([*]u32, @ptrFromInt(g_base + off))[0..words];
            self.copper_v = @intCast((off - hw.OFF_VRAM) / 16);
        }
        writeU16(hw.REG_FB_COPPER + @as(usize, self.id) * 2, self.copper_v);
        return self.copper_words;
    }

    /// The region offset of this plane's pixel (x, y): what a copper LBASE names (zg.linelist).
    pub fn lineAddr(self: *const LogicalFB, x: u32, y: u32) u32 {
        const origin: u32 = @intCast(@intFromPtr(self.fb) - g_base);
        return origin + y * self.stride + x;
    }

    pub fn clearCopperList(self: *LogicalFB) void {
        writeU16(hw.REG_FB_COPPER + @as(usize, self.id) * 2, 0);
    }

    // The published list's buffer, or null (none, or a handler installed since replaced it).
    pub fn copperBuffer(self: *const LogicalFB) ?[]u32 {
        const v = std.mem.readInt(u16, @as(*const [2]u8, @ptrFromInt(g_base + hw.REG_FB_COPPER + @as(usize, self.id) * 2)), .little);
        return if (v != 0 and v == self.copper_v) self.copper_words else null;
    }

    // Turn this plane into an OVERSCAN plane: a 400×280 buffer in PHYSICAL coords
    // (0..400, 0..280). The borders stay CLOSED — only the visible 320×200 window
    // shows — until the scene "opens" a border with the authentic resolution-flicker
    // trick: call flickerBorder() from this plane's HBL handler, at OVERSCAN_MAGIC_X,
    // on the scanline of the border you want. See docs/hardware/HW_API.md "Opening the borders".
    pub fn setOverscanBuffer(self: *LogicalFB) void {
        self.stride = PHYSICAL_WIDTH;
        self.fb_w = PHYSICAL_WIDTH;
        self.fb_h = PHYSICAL_HEIGHT;
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, hw.STRIDE_FULLSCREEN);
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), hw.FB_MODE_OVERSCAN);
        self.bind(vramAlloc(hw.FULLSCREEN_FB_BYTES));
        self.clearFrameBuffer(0);
    }

    // Turn this plane into an OVERSCAN plane backed by a BIGGER-than-window buffer,
    // so the 400×280 overscan window can be panned across it with setScroll() —
    // hardware scroll and open borders at the same time. No machine change was
    // needed: renderPlaneOverscan() already reads the buffer through FB_BASE (the
    // pan point) with FB_STRIDE as the row pitch. Borders are still EARNED —
    // flickerBorder() from this plane's HBL at OVERSCAN_MAGIC_X, exactly as for
    // setOverscanBuffer(). Draw in buffer coords (0..buf_w, 0..buf_h), and keep
    // the pan inside 0..buf_w-PHYSICAL_WIDTH / 0..buf_h-PHYSICAL_HEIGHT.
    // Since HW 1.10.0 HSCROLL is re-read every line here too (setScrollFine from a
    // handler, or the copper list's REG HSCROLL): a per-line fine scroll, no wrap.
    // A buffer SMALLER than the overscan window would make the machine read past
    // the allocation on every frame — a silent VRAM corruption, not a trap, since
    // nothing bounds-checks the composite. So the size is clamped up to the window
    // rather than trusted; the caller still owes the pan clamp above.
    pub fn setOverscanScrollPlane(self: *LogicalFB, buf_w: u16, buf_h: u16) void {
        const w = @max(buf_w, PHYSICAL_WIDTH);
        const h = @max(buf_h, PHYSICAL_HEIGHT);
        self.stride = w;
        self.fb_w = w;
        self.fb_h = h;
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, w);
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), hw.FB_MODE_OVERSCAN);
        self.bind(vramAlloc(@as(usize, w) * @as(usize, h)));
        self.clearFrameBuffer(0);
    }

    // Open a border, ST-style, from THIS plane's per-plane HBL handler: flicker the
    // resolution register (RES_MEDIUM -> RES_PLANES). The sealed machine can't trap
    // writes to shared memory, so we also bump REG_RES_FLICKER — the latch it samples
    // once per scanline. The plane's HBL must fire at OVERSCAN_MAGIC_X (± tolerance)
    // or that line's border shows garbage — a mistimed trick, exactly as on real HW.
    // Flicker in a border band (top/bottom) opens it from that row down; flicker on a
    // visible line opens both side borders for that line (re-open sides every line).
    pub fn flickerBorder(_: *LogicalFB) void {
        writeU8(hw.REG_RESOLUTION, hw.RES_MEDIUM);
        writeU8(hw.REG_RESOLUTION, hw.RES_PLANES);
        writeU16(hw.REG_RES_FLICKER, readU16(hw.REG_RES_FLICKER) +% 1);
    }

    pub const Borders = enum { all, top_bottom };

    // Make this an overscan plane and open its borders with the flicker trick:
    // .all flickers every line (top, sides, bottom), .top_bottom only the border
    // bands (MAXI). Replaces this plane's HBL handler; a scene that also needs
    // per-line rasters uses copper.install(fb, entries, .{ .flicker = true }).
    // Every enabled overscan plane needs this for itself: the machine replays a
    // plane's HBLs while rendering THAT plane.
    pub fn openBorders(self: *LogicalFB, which: Borders) void {
        self.setOverscanBuffer();
        self.setFrameBufferHBLHandlerPure(OVERSCAN_MAGIC_X, switch (which) {
            .all => flickerAllHbl,
            .top_bottom => flickerBandsHbl,
        });
    }

    // True when this plane's per-plane HBL receives PHYSICAL lines 0..279 (overscan,
    // fullscreen, full-raster medium), false for LOGICAL lines 0..199 (normal, scroll,
    // medium) — machine/video.zig's renderPlane* loops.
    pub fn hblLinesArePhysical(self: *const LogicalFB) bool {
        const mode = @as(*const u8, @ptrFromInt(g_base + hw.REG_FB_MODE + @as(usize, self.id))).*;
        return switch (mode) {
            hw.FB_MODE_OVERSCAN, hw.FB_MODE_FULLSCREEN, hw.FB_MODE_TRUECOLOR_FULL => true,
            hw.FB_MODE_MEDIUM => self.stride >= RASTER_WIDTH,
            else => false,
        };
    }

    // Turn this plane into a SCROLL plane: back it with a bigger-than-screen
    // buffer (buf_w x buf_h). Draw into it at buffer coordinates via the normal
    // methods; the visible 320x200 window is panned with setScroll()/setScrollFine().
    pub fn setScrollPlane(self: *LogicalFB, buf_w: u16, buf_h: u16) void {
        self.stride = buf_w;
        self.fb_w = buf_w;
        self.fb_h = buf_h;
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, buf_w);
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), hw.FB_MODE_SCROLL);
        self.bind(vramAlloc(@as(usize, buf_w) * @as(usize, buf_h)));
        self.clearFrameBuffer(0);
    }

    // Turn this plane into a TRUE-COLOUR plane (HW 1.15.0, zg.tc): RGB565, two bytes a pixel,
    // no palette. .window: 320x200 in the visible window (logical HBL lines); .full: 400x280
    // over the whole raster, borders open (physical lines). FB_STRIDE is in bytes (640 / 800),
    // so setScroll's x and setScrollFine are byte offsets; bit 0 of a line address is ignored.
    // The u8 drawing methods do not apply: draw through the returned Fb.
    pub fn setTruecolorPlane(self: *LogicalFB, size: tc.Size) tc.Fb {
        const full = size == .full;
        self.stride = if (full) hw.TRUECOLOR_FULL_STRIDE else hw.TRUECOLOR_STRIDE;
        self.fb_w = tc.width(size);
        self.fb_h = tc.height(size);
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, self.stride);
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), if (full) hw.FB_MODE_TRUECOLOR_FULL else hw.FB_MODE_TRUECOLOR);
        self.bind(vramAlloc(tc.bytes(size)));
        self.clearFrameBuffer(0);
        return tc.view(self.fb, size);
    }

    // The true-colour fade of this plane (HW 1.16.0): coef 0 (none) .. 31 (full black or white),
    // applied by the machine to every pixel from the next line composited; the pixels stay.
    pub fn setTruecolorFade(self: *LogicalFB, coef: u5, dir: tc.Dir) void {
        writeU8(hw.REG_TC_FADE + @as(usize, self.id), tc.fadeCtl(coef, dir));
    }

    // A signed tint per channel (HW 1.16.0), added after the fade and clamped to 0..255: a flash,
    // a tint, a colour cycle of the whole plane. All zero is none.
    pub fn setTruecolorOffset(self: *LogicalFB, r: i8, g: i8, b: i8) void {
        const id: usize = self.id;
        writeU8(hw.REG_TC_OFS_R + id, @bitCast(r));
        writeU8(hw.REG_TC_OFS_G + id, @bitCast(g));
        writeU8(hw.REG_TC_OFS_B + id, @bitCast(b));
    }

    // How this plane's layer mixes over the planes below it (HW 1.22.0, zg.blend; caps fresco_blend, else ALPHA).
    pub fn setBlendMode(self: *LogicalFB, m: blend.Mode) void {
        writeU16(hw.REG_BLEND, blend.withMode(readU16(hw.REG_BLEND), @intCast(self.id), m));
    }

    // A true-colour plane's pixels equal to the key colour (ZigOS.setTruecolorKeyColour) are transparent
    // (HW 1.22.0, caps fresco_blend; else the plane stays opaque). The key is the pixel before the fade.
    pub fn setTruecolorKey(self: *LogicalFB, on: bool) void {
        writeU16(hw.REG_BLEND, blend.withKey(readU16(hw.REG_BLEND), @intCast(self.id), on));
    }

    // Show another true-colour buffer (zg.truecolorBuffer) from the next frame: FB_BASE moves,
    // the pixels stay. Returns the buffer it showed before, to draw the next frame in.
    pub fn showTruecolor(self: *LogicalFB, next: tc.Fb) tc.Fb {
        const size: tc.Size = if (self.fb_w == tc.width(.full)) .full else .window;
        const before = tc.view(self.fb, size);
        self.fb = @ptrCast(next.pixels);
        self.setScroll(0, 0);
        return before;
    }

    // Pan the visible window to buffer pixel (x, y) — coarse hardware scroll (moves
    // the plane's read base; the backing buffer / draw origin stays put).
    pub fn setScroll(self: *LogicalFB, x: u32, y: u32) void {
        const origin: u32 = @intCast(@intFromPtr(self.fb) - g_base);
        writeU32(hw.REG_FB_BASE + @as(usize, self.id) * 4, origin + y * self.stride + x);
    }

    // Per-line horizontal offset (added on top of setScroll). In SCROLL mode this
    // is re-read every scanline, so setting it from an HBL handler distorts the
    // image line-by-line (sine wobble / shear).
    pub fn setScrollFine(self: *LogicalFB, hs: u16) void {
        writeU16(hw.REG_HSCROLL + @as(usize, self.id) * 2, hs);
    }

    // Turn this plane into a MEDIUM-res plane (640x200, 1:1 into the raster).
    // Coordinates are 0..640 / 0..200; the machine composites it crisply (no
    // pixel doubling). Use 2 medium planes for a 4-colour GEM-style screen.
    pub fn setMediumPlane(self: *LogicalFB) void {
        self.stride = MEDIUM_WIDTH;
        self.fb_w = MEDIUM_WIDTH;
        self.fb_h = MEDIUM_HEIGHT;
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, MEDIUM_WIDTH);
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), hw.FB_MODE_MEDIUM);
        writeU8(hw.REG_RESOLUTION, hw.RES_MEDIUM); // default the screen to medium (HBL can switch per line)
        self.bind(vramAlloc(hw.MEDIUM_FB_BYTES));
        self.clearFrameBuffer(0);
    }

    // Turn this plane into a MEDIUM-res plane covering the WHOLE 800x280 raster,
    // borders included — the medium twin of the low-res Option-B overscan. The
    // visible window is the centre 640x200 at (80,40); coordinates here are
    // PHYSICAL, so (0,0) is the top-left of the border.
    //
    // The sealed machine already does this: renderPlaneMedium() switches to
    // full-raster compositing when a plane's stride reaches RASTER_WIDTH, which is
    // the only signal it gets. So this is a plain ZigOS helper, not HW work — it
    // replaces the deleted setMediumFullscreen(), whose removal during the
    // overscan rework is what parked apps/zig/scenes/medium_overscan.zig.
    pub fn setMediumOverscan(self: *LogicalFB) void {
        self.stride = RASTER_WIDTH;
        self.fb_w = RASTER_WIDTH;
        self.fb_h = RASTER_HEIGHT;
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, RASTER_WIDTH); // >= 800: the machine's cue
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), hw.FB_MODE_MEDIUM);
        writeU8(hw.REG_RESOLUTION, hw.RES_MEDIUM);
        self.bind(vramAlloc(hw.MEDIUM_FULL_FB_BYTES)); // 224000, from the 1 MiB VRAM pool
        self.clearFrameBuffer(0);
    }

    // Switch an already-medium plane (setMediumPlane) between LOW (320, drawn
    // pixel-doubled) and MEDIUM (640, 1:1) at runtime WITHOUT reallocating: the
    // 640-wide buffer holds a 320 image too (stride 320 uses its first columns).
    // Redraw after switching (content is stride-dependent).
    pub fn setResLow(self: *LogicalFB) void {
        self.stride = WIDTH;
        self.fb_w = WIDTH;
        self.fb_h = HEIGHT;
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, WIDTH);
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), hw.FB_MODE_NORMAL);
        writeU8(hw.REG_RESOLUTION, hw.RES_PLANES);
    }
    pub fn setResMedium(self: *LogicalFB) void {
        self.stride = MEDIUM_WIDTH;
        self.fb_w = MEDIUM_WIDTH;
        self.fb_h = MEDIUM_HEIGHT;
        writeU16(hw.REG_FB_STRIDE + @as(usize, self.id) * 2, MEDIUM_WIDTH);
        writeU8(hw.REG_FB_MODE + @as(usize, self.id), hw.FB_MODE_MEDIUM);
        writeU8(hw.REG_RESOLUTION, hw.RES_MEDIUM);
    }

    // The desk mode (HW 1.17.0, docs/hardware/HW_API.md "Desk mode"): plane 0 alone, 640x480 at 1:1, for
    // GEM and tools. Allocates its 307,200 bytes 64-aligned from the VRAM pool (once a scene: it
    // keeps the buffer when it leaves and comes back), clears it, and stores all 256 entries of
    // palette 0 again: the board shows them from a mirror that only CPU stores fill. Errors (and
    // changes nothing) on another plane, where the machine has no desk mode (an older board
    // bitstream: the cart then stays in its mode, e.g. medium), or when the pool is full.
    pub fn setDeskPlane(self: *LogicalFB) error{ NotPlaneZero, DeskUnavailable, VramFull }!void {
        return self.setDeskPlaneRows(hw.DESK_HEIGHT);
    }

    // setDeskPlane on a TALL buffer: `rows` (>= 480) rows of 640 bytes, 64-aligned, for a cart that
    // pans the 480-row window over it with setScroll(0, y) (the NFO viewer: zigdemo/nfo_plane.zig).
    // The buffer is NOT cleared (a blitter fill stops at row 199 on a stride-640 plane): the cart
    // paints every row. Like setDeskPlane, the first call of a scene allocates and later calls keep
    // that buffer, whatever `rows` they pass.
    pub fn setDeskPlaneRows(self: *LogicalFB, rows: u32) error{ NotPlaneZero, DeskUnavailable, VramFull }!void {
        if (self.id != 0) return error.NotPlaneZero;
        if (hw.hwDeskAvailable() == 0) return error.DeskUnavailable;
        const fresh = self.desk_off == 0;
        const bytes = @as(usize, hw.DESK_WIDTH) * @max(rows, hw.DESK_HEIGHT);
        if (fresh) self.desk_off = vramTry(bytes, 64) orelse return error.VramFull;
        self.bind(self.desk_off);
        self.stride = hw.DESK_WIDTH;
        self.fb_w = hw.DESK_WIDTH;
        self.fb_h = hw.DESK_HEIGHT;
        if (fresh and rows <= hw.DESK_HEIGHT) self.clearFrameBuffer(0);
        const pal: [*]volatile u32 = @ptrCast(self.palette);
        for (0..256) |i| pal[i] = pal[i];
        writeU8(hw.REG_RESOLUTION, hw.RES_DESK);
    }
    // Back from the desk to a low-res plane on setDeskPlane's buffer (its first 320x200 bytes, as
    // setResLow), whichever buffer a flip left on screen: redraw after switching.
    pub fn leaveDesk(self: *LogicalFB) void {
        if (self.desk_off != 0) self.bind(self.desk_off);
        self.setResLow(); // RES_PLANES, stride 320, FB_MODE normal
    }
    pub fn isDesk(self: *const LogicalFB) bool {
        _ = self;
        return @as(*const u8, @ptrFromInt(g_base + hw.REG_RESOLUTION)).* == hw.RES_DESK;
    }

    pub fn getRenderTarget(self: *LogicalFB) RenderTarget {
        return RenderTarget{ .fb = self };
    }

    // --- Palette management ---
    pub fn setPalette(self: *LogicalFB, entries: [256]Color) void {
        // Stores only the entries that change: on the board every store is a
        // bus write (write-through D-cache) and a load is not, and screens call
        // this from HBL handlers with a palette that is mostly what it holds.
        for (entries, 0..) |c, i| {
            const v = c.toRGBA();
            if (self.palette[i] != v) self.palette[i] = v;
        }
    }

    pub fn setPaletteEntry(self: *LogicalFB, entry: u8, value: Color) void {
        self.palette[entry] = value.toRGBA();
    }

    pub fn getPaletteEntry(self: *LogicalFB, entry: u8) Color {
        return Color.fromRGBA(self.palette[entry]);
    }

    pub fn setFramebufferBackgroundColor(self: *LogicalFB, pal_entry: u8) void {
        self.back_color = pal_entry;
    }

    pub fn setPixelValue(self: *LogicalFB, x: u16, y: u16, pal_entry: u8) void {
        if ((x < self.fb_w) and (y < self.fb_h)) {
            self.fb[@as(u32, y) * @as(u32, self.stride) + @as(u32, x)] = pal_entry;
        }
    }

    pub fn drawScanline(self: *LogicalFB, x1: u16, x2: u16, y: u16, pal_entry: u8) void {
        if ((x1 < self.fb_w) and (x2 < self.fb_w) and (y < self.fb_h)) {
            // x1 up to x2 EXCLUSIVE (empty when x2 <= x1), as the byte loop drew it.
            if (x2 <= x1) return;
            const index: u32 = @as(u32, y) * @as(u32, self.stride) + @as(u32, x1);
            @memset(self.fb[index..][0 .. x2 - x1], pal_entry);
        }
    }

    // CHISEL fills (chisel.zig), same bytes as the memset they replace:
    // on the board a memset is ~60 cycles a word of blocking DDR stores, a
    // CHISEL fill ~1.85 cycles a byte (64000 bytes: ~1 Mc -> ~0.12 Mc).
    pub fn clearFrameBuffer(self: *LogicalFB, pal_entry: u8) void {
        chisel.clear(g_base, self.fb, self.stride, self.fb_h, pal_entry);
    }

    pub fn setFrameBufferHBLHandler(self: *LogicalFB, position: u16, handler: *const fn (*LogicalFB, *ZigOS, u16, u16) void) void {
        // The library's own flicker handlers are pure whoever installs them.
        self.publishHBL(position, handler, handler == &flickerAllHbl or handler == &flickerBandsHbl);
    }

    // A PURE handler (memmap REG_FB_HBL_PURE, 1.8.0): it writes only THIS plane's palette
    // and/or calls flickerBorder(), and reads only tables, what frame() wrote and the line.
    // No other state: no other plane's palette or registers, no HSCROLL or RESOLUTION of
    // its own, no pixels, no variable another handler or frame() reads. The board then runs
    // it between other planes' passes of the same line (fpga/cycles/vseq_group.c), which
    // moves each line once for the whole run of planes; the browser ignores the flag.
    // A wrong claim changes the board's picture: the gate replays every flagged cart in
    // that order (fpga/tools/video_order_pure.py).
    pub fn setFrameBufferHBLHandlerPure(self: *LogicalFB, position: u16, handler: *const fn (*LogicalFB, *ZigOS, u16, u16) void) void {
        self.publishHBL(position, handler, true);
    }

    fn publishHBL(self: *LogicalFB, position: u16, handler: *const fn (*LogicalFB, *ZigOS, u16, u16) void, pure: bool) void {
        self.fb_hbl_handler = handler;
        self.fb_hbl_handler_position = position;
        // Publish to the machine: a non-zero id (plane+1) + the x position.
        writeU16(hw.REG_FB_HBL_ID + @as(usize, self.id) * 2, @as(u16, self.id) + 1);
        writeU16(hw.REG_FB_HBL_POS + @as(usize, self.id) * 2, position);
        writeU8(hw.REG_FB_HBL_PURE + @as(usize, self.id), @intFromBool(pure));
        self.clearCopperList(); // a handler replaces a copper list, as it replaced copper's handler
    }

    pub fn clearFrameBufferHBLHandler(self: *LogicalFB) void {
        self.fb_hbl_handler = null;
        writeU16(hw.REG_FB_HBL_ID + @as(usize, self.id) * 2, 0);
        writeU8(hw.REG_FB_HBL_PURE + @as(usize, self.id), 0);
    }

    // Fill a rectangle (signed, clipped to the plane) with one index: a @memset
    // a row, where carts looped over setPixelValue (a bounds test, a multiply
    // and a bus write per pixel on the board).
    pub fn fillRect(self: *LogicalFB, x: i32, y: i32, w: usize, h: usize, pal_entry: u8) void {
        blit.Dst.plane(self).fill(x, y, w, h, pal_entry);
    }
};

// --------------------------------------------------------------------------
// Zig OS
// --------------------------------------------------------------------------
// A clipping rectangle for text, in framebuffer pixels. UNBOUNDED is "the whole
// framebuffer" — blitGlyphs always clips to that as well.
pub const Clip = struct {
    x0: i16,
    y0: i16,
    x1: i16,
    y1: i16,
    pub const UNBOUNDED = Clip{ .x0 = 0, .y0 = 0, .x1 = 32767, .y1 = 32767 };
};

// Row-major 1 byte/pixel glyph blit, CLIPPED to `clip` and to the framebuffer. Glyph N of an
// fw x fh font lives at N*(fw*fh) as one byte per pixel (1 = ink). Clipping is
// per pixel rather than per character: text that starts off-screen still shows
// its visible columns, and — the reason this exists — text running past the
// right edge is CUT instead of wrapping onto the next scanline (which used to
// spray window titles and icon labels across the desktop).
fn blitGlyphs(lfb: *LogicalFB, text: []const u8, x: i16, y: i16, ink: u8, paper: u8, font: []const u8, fw: i16, fh: i16, clip: Clip) void {
    // One clipped span a screen row, a word store at a time (glyph_line.zig);
    // it was four edge tests and a byte store per pixel.
    glyph_line.draw(.{ .fb = lfb.fb, .stride = lfb.stride, .w = lfb.fb_w, .h = lfb.fb_h }, text, x, y, ink, paper, font, fw, fh, .{ .x0 = clip.x0, .y0 = clip.y0, .x1 = clip.x1, .y1 = clip.y1 });
}

// blit.Dst.fill's CHISEL path (blit.chisel.fill).
fn chiselFill(at: [*]u8, stride: usize, w: usize, h: usize, v: u8) bool {
    if (stride > 0xFFFF or w > 0xFFFF or h > 0xFFFF) return false;
    return chisel.fillRect(g_base, at, @intCast(stride), @intCast(w), @intCast(h), v);
}

// blit.blit's copy-ink CHISEL path (blit.chisel.copy).
fn chiselCopy(at: [*]u8, stride: usize, from: [*]const u8, from_stride: usize, w: usize, h: usize, key: ?u8) bool {
    if (stride > 0xFFFF or from_stride > 0xFFFF or w > 0xFFFF or h > 0xFFFF) return false;
    return chisel.copyRect(g_base, at, @intCast(stride), from, @intCast(from_stride), @intCast(w), @intCast(h), key);
}

pub const ZigOS = struct {
    background_color: Color = Color{ .r = 0, .g = 0, .b = 0, .a = 0 },
    // View onto the shared physical framebuffer. Writing it is the out-of-ABI
    // "overscan" escape hatch (§2: memory is not sealed, only code is); the
    // sanctioned way to reach the borders is RESOLUTION + a border HBL handler.
    physical_framebuffer: *[RASTER_HEIGHT][RASTER_WIDTH]u32 = undefined,
    lfbs: [NB_PLANES]LogicalFB = undefined,
    hbl_handler: ?*const fn (*ZigOS, u16) void = null,
    system_font: []const u8 = undefined,
    system_font_6: []const u8 = undefined, // 6x6 (icon labels)
    // Mirror of the audio thread's YM2149 registers, pushed in from JS so scenes
    // can visualize the chip. 0..13 are the standard PSG registers.
    ym_regs: [16]u8 = [_]u8{0} ** 16,
    // Active audio player (0 none, 1 MOD, 2 YM, 3 sample) + per-channel scope
    // captures, both pushed in from JS for the music scene's oscilloscope.
    audio_mode: u8 = 0,
    scopes: [4][SCOPE_LEN]f32 = std.mem.zeroes([4][SCOPE_LEN]f32),
    /// Milliseconds into the playing tune — the clock a screen syncs to when
    /// its animation is written against the music rather than the frame count.
    song_ms: u32 = 0,

    // Bind the system fonts and NOTHING else — no registers, no VRAM allocation.
    //
    // For a consumer that needs to DRAW TEXT over a framebuffer somebody else
    // owns: the ROM chip does this so it can render GEM widgets for an app
    // written in C or Rust, which has no ZigOS of its own to lend. Calling the
    // full init() there would reset the machine's registers and reallocate every
    // plane out from under the running app.
    pub fn initTextOnly(self: *ZigOS) void {
        self.system_font = SYSTEM_FONT;
        self.system_font_6 = SYSTEM_FONT_6;
    }

    // KESTREL's lazy CHISEL wait (chisel_async.zig): with async on, hwBlit and
    // ZigOS's own CHISEL clears/copies return while CHISEL still draws; keep the
    // CPU off those pixels until blitSync(). No effect in the browser.
    pub fn blitAsync(_: *ZigOS, on: bool) void {
        chisel_async.setAsync(g_base, on);
    }
    pub fn blitSync(_: *ZigOS) void {
        chisel_async.sync(g_base);
    }

    // dst = src, the CPU below chisel_copy.COPY_MIN bytes and CHISEL above when dst is
    // in VRAM (KESTREL: ~2.7 vs ~1.3 cycles a byte). Same bytes either way.
    pub fn copyMem(_: *ZigOS, dst: []u8, src: []const u8) void {
        chisel_copy.copy(g_base, dst, src);
    }

    pub fn init(self: *ZigOS) void {
        g_base = @intCast(hw.hwVideoBase());
        blit.chisel.fill = chiselFill;
        blit.chisel.copy = chiselCopy;
        Console.log("ZigOS: video hardware base @ {x}", .{g_base});

        self.physical_framebuffer = @ptrFromInt(g_base + hw.OFF_PFB);
        self.system_font = SYSTEM_FONT;
        self.system_font_6 = SYSTEM_FONT_6;
        self.hbl_handler = null;

        // default registers
        writeU8(hw.REG_RESOLUTION, hw.RES_PLANES);
        self.background_color = Color{ .r = 0, .g = 0, .b = 0, .a = 255 }; // black borders unless the scene sets one (Matt, 2026-10-18)
        writeU32(hw.REG_BACKGROUND, self.background_color.toRGBA());

        // Allocate each plane a normal (320×200) framebuffer from the VRAM pool.
        // A scene upgrades a plane with setOverscanBuffer() (allocates 400×280).
        vram_top = hw.OFF_VRAM;
        for (&self.lfbs, 0..) |*lfb, idx| {
            lfb.id = @intCast(idx);
            lfb.bind(vramAlloc(hw.NORMAL_FB_BYTES));
            lfb.init(self);
        }
    }

    // Reset the machine to a freshly-booted state so a DIFFERENT scene can be
    // started at runtime (the boot->cart hand-off and the effects menu use this).
    // Like init() but without re-discovering the video base, and it ALSO clears
    // the per-plane hardware mode/stride/scroll/HBL registers a previous scene
    // may have set (plain init() leaves those stale, which would corrupt the
    // next scene). Safe only after init() has run once (sets base/fonts).
    pub fn resetForScene(self: *ZigOS) void {
        self.removeHBLHandler();

        writeU8(hw.REG_RESOLUTION, hw.RES_PLANES);
        writeU16(hw.REG_BLEND, 0); // HW 1.22.0: every plane ALPHA, no key (a scene never inherits another's)
        self.background_color = Color{ .r = 0, .g = 0, .b = 0, .a = 255 }; // black borders unless the scene sets one (Matt, 2026-10-18)
        writeU32(hw.REG_BACKGROUND, self.background_color.toRGBA());

        vram_top = hw.OFF_VRAM;
        for (&self.lfbs, 0..) |*lfb, idx| {
            lfb.id = @intCast(idx);
            writeU8(hw.REG_FB_MODE + idx, hw.FB_MODE_NORMAL);
            writeU16(hw.REG_FB_STRIDE + idx * 2, WIDTH);
            writeU16(hw.REG_HSCROLL + idx * 2, 0);
            lfb.clearFrameBufferHBLHandler();
            lfb.bind(vramAlloc(hw.NORMAL_FB_BYTES));
            lfb.init(self);
        }
    }

    // The colour every keyed true-colour plane leaves transparent (HW 1.22.0, REG_TC_KEY: one for all planes).
    pub fn setTruecolorKeyColour(self: *ZigOS, rgb565: u16) void {
        _ = self;
        writeU16(hw.REG_TC_KEY, rgb565);
    }

    // --- Features ---
    pub fn nop(self: *ZigOS) void {
        _ = self;
    }

    // Draw text in the 8x8 system font. x/y are SIGNED: GUI text can start off
    // the left/top edge (a window dragged past the border) and must be cut, not
    // wrapped onto the neighbouring scanline.
    pub fn printText(self: *ZigOS, lfb: *LogicalFB, text: []const u8, x: i16, y: i16, fg_color_index: u8, bg_color_index: u8) void {
        blitGlyphs(lfb, text, x, y, fg_color_index, bg_color_index, self.system_font, SYSTEM_FONT_WIDTH, SYSTEM_FONT_HEIGHT, Clip.UNBOUNDED);
    }

    // Draw text in the 8x8 font, confined to `clip` — for text whose glyph cell
    // has to overlap its neighbours (a menu separator's underscore sits low in
    // its cell, so the cell reaches up into the row above).
    pub fn printTextClipped(self: *ZigOS, lfb: *LogicalFB, text: []const u8, x: i16, y: i16, fg_color_index: u8, bg_color_index: u8, clip: Clip) void {
        blitGlyphs(lfb, text, x, y, fg_color_index, bg_color_index, self.system_font, SYSTEM_FONT_WIDTH, SYSTEM_FONT_HEIGHT, clip);
    }

    // Draw text in the 6x6 system font (icon labels).
    pub fn printTextSmall(self: *ZigOS, lfb: *LogicalFB, text: []const u8, x: i16, y: i16, fg_color_index: u8, bg_color_index: u8) void {
        blitGlyphs(lfb, text, x, y, fg_color_index, bg_color_index, self.system_font_6, SMALL_FONT_WIDTH, SMALL_FONT_HEIGHT, Clip.UNBOUNDED);
    }

    // The 6x6 font confined to `clip` (GEM 5's engine draws ZigGEM's dialogs into one clip).
    pub fn printTextSmallClipped(self: *ZigOS, lfb: *LogicalFB, text: []const u8, x: i16, y: i16, fg_color_index: u8, bg_color_index: u8, clip: Clip) void {
        blitGlyphs(lfb, text, x, y, fg_color_index, bg_color_index, self.system_font_6, SMALL_FONT_WIDTH, SMALL_FONT_HEIGHT, clip);
    }

    // --- Framebuffer / register management ---
    pub fn setResolution(self: *ZigOS, res: Resolution) void {
        _ = self;
        writeU8(hw.REG_RESOLUTION, switch (res) {
            .planes => hw.RES_PLANES,
            .truecolor => hw.RES_TRUECOLOR,
            .medium => hw.RES_MEDIUM,
        });
    }

    pub fn setBackgroundColor(self: *ZigOS, color: Color) void {
        self.background_color = color;
        writeU32(hw.REG_BACKGROUND, color.toRGBA());
    }

    pub fn getBackgroundColor(self: *ZigOS) Color {
        _ = self;
        return Color.fromRGBA(readU32(hw.REG_BACKGROUND));
    }

    pub fn setHBLHandler(self: *ZigOS, handler: *const fn (*ZigOS, u16) void) void {
        self.hbl_handler = handler;
        writeU16(hw.REG_GLOBAL_HBL_ID, hw.HBL_GLOBAL_ID);
    }

    pub fn removeHBLHandler(self: *ZigOS) void {
        self.hbl_handler = null;
        writeU16(hw.REG_GLOBAL_HBL_ID, 0);
    }

    // Called (via the demo module's exported hblDispatch) by the sealed machine
    // when the render pipeline reaches an HBL point. Integer ids in, Zig handler
    // calls out — the machine never holds a function pointer.
    pub fn dispatchHBL(self: *ZigOS, id: u32, plane: u32, line: u32, x: u32) void {
        if (id == hw.HBL_GLOBAL_ID) {
            if (self.hbl_handler) |h| h(self, @intCast(line));
        } else {
            const fb = &self.lfbs[@intCast(plane)];
            if (fb.fb_hbl_handler) |h| h(fb, self, @intCast(line), @intCast(x));
        }
    }
};
