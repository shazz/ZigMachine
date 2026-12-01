# ZigMachine — ZigOS API (ZIGOS_API)

**ZigOS** is the OPEN OS/library layer you write effects and scenes against. It is
plain Zig source you compile into your own `demo.wasm`; it sits on top of the
sealed hardware (see **HW_API.md**) and hides the raw memory map behind a small,
stable object API. You may read and extend ZigOS freely — it is the part of the
console that is *yours*.

Source: `zigos/zigos.zig` (the library) and `zigos/players/mod.zig` /
`zigos/players/ym_player.zig` (the players). Reference scene: `apps/scenes/music_debug.zig`.

---

## 1. Constants

```zig
PHYSICAL_WIDTH  = 400   PHYSICAL_HEIGHT = 280   // the full framebuffer (with borders)
WIDTH           = 320   HEIGHT          = 200   // the visible screen
NB_PLANES       = 4
HORIZONTAL_BORDERS_WIDTH = 40   VERTICAL_BORDERS_HEIGHT = 40
SCOPE_LEN       = 128                            // per-channel audio scope length
```

## 2. Colours

```zig
pub const Color = struct { r: u8, g: u8, b: u8, a: u8,
    pub fn toRGBA(self) u32
    pub fn fromRGBA(v: u32) Color
};
```

Alpha matters: planes are composited by the front-end as stacked transparent
canvases, so a palette entry with `a = 0` is transparent (lets lower planes show
through) and `a = 255` is opaque.

## 3. Scene contract

A scene is a `Demo` struct exposing three methods; the host calls them each frame.

```zig
pub const Demo = struct {
    pub fn init(self: *Demo, zigos: *ZigOS) void      // set up planes, palettes, HBL handlers
    pub fn update(self: *Demo, zigos: *ZigOS, dt: f32) void  // advance state (no drawing)
    pub fn render(self: *Demo, zigos: *ZigOS, dt: f32) void  // draw into the logical framebuffers
};
```

Select the active scene at compile time in `floppy.zig`.

## 4. `ZigOS`

The machine handle passed to every scene method.

```zig
lfbs: [NB_PLANES]LogicalFB                 // the 4 logical framebuffers (planes)
system_font: []const u8                    // 8x8 1-bit system font (used by printText)

// audio state, mirrored in from the worklet each frame (for visualisers):
ym_regs: [16]u8                            // live YM2149 registers
audio_mode: u8                             // 0 none, 1 MOD, 2 YM, 3 sample
scopes: [4][SCOPE_LEN]f32                  // per-channel oscilloscope captures

physical_framebuffer: *[PHYSICAL_HEIGHT][PHYSICAL_WIDTH]u32  // see §7 (overscan escape hatch)

pub fn setResolution(self, res: Resolution) void      // .planes | .truecolor (opens borders)
pub fn setBackgroundColor(self, color: Color) void    // border/background colour
pub fn getBackgroundColor(self) Color
pub fn setHBLHandler(self, handler) void              // global per-scanline handler (see §6)
pub fn removeHBLHandler(self) void
pub fn printText(self, lfb: *LogicalFB, text, x, y, fg_index, bg_index) void
```

## 5. `LogicalFB` (a plane)

Each plane is 320×200 palette indices + a 256-entry palette. Obtain one with
`&zigos.lfbs[i]`.

```zig
is_enabled: bool                           // set true to composite this plane
id: u8

pub fn setPixelValue(self, x: u16, y: u16, pal_entry: u8) void
pub fn drawScanline(self, x1: u16, x2: u16, y: u16, pal_entry: u8) void
pub fn clearFrameBuffer(self, pal_entry: u8) void

pub fn setPalette(self, entries: [256]Color) void
pub fn setPaletteEntry(self, entry: u8, value: Color) void
pub fn getPaletteEntry(self, entry: u8) Color
pub fn setFramebufferBackgroundColor(self, pal_entry: u8) void

pub fn getRenderTarget(self) RenderTarget  // pass to effects that draw into a target
pub fn setFrameBufferHBLHandler(self, position: u16, handler) void   // per-plane HBL (see §6)
pub fn setFrameBufferHBLHandlerPure(self, position: u16, handler) void // the same, handler declared pure (1.8.0): own palette and/or flickerBorder() only; the board composites the plane line by line with its neighbours
pub fn copperList(self, words: usize) ?[]u32                         // 1.9.0: this plane's copper list buffer in VRAM, published (machine/copper.zig)
pub fn copperBuffer(self) ?[]u32                                     // the published list, or null (a handler installed since replaced it)
```

`RenderTarget` is a small union (`.fb` | `.render_buffer`) with `setPixelValue`
and `clearFrameBuffer`, so an effect can render into either a plane or a scratch
buffer.

### Typical scene setup

```zig
var p0 = &zigos.lfbs[0];
p0.is_enabled = true;
p0.setPaletteEntry(0, Color{ .r = 0, .g = 0, .b = 0, .a = 0 }); // transparent bg
// ... draw with p0.setPixelValue(x, y, index) in render()
```

## 6. HBL handlers (rasters)

Per-scanline callbacks are how you do copper-style raster effects. Register a Zig
function; the sealed machine invokes it (via `hblDispatch`) as it renders.

```zig
// Per-plane: fires on plane `p2` at x == position, every scanline.
fn scrollRaster(fb: *LogicalFB, zigos: *ZigOS, line: u16, col: u16) void {
    fb.setPaletteEntry(SCROLL, COPPER[(line + offset) % 256]); // recolour per scanline
}
p2.setFrameBufferHBLHandler(0, scrollRaster);

// Global: fires once per scanline during the clear (good for a per-line background).
fn bgRaster(zigos: *ZigOS, line: u16) void { zigos.setBackgroundColor(...); }
zigos.setHBLHandler(bgRaster);
```

Handlers write palettes/registers in the shared region; the machine reads the
updated values for the pixels it draws after the HBL point — that's the raster.
Your `*const fn` never leaves ZigOS; only an integer id crosses to the machine.

### Copper, blit and openBorders (reusable helpers)

**`zg.copper`**: per-line palette tables with one HBL per plane. Tables are
always indexed by PHYSICAL row (0..279). The handler maps the machine's line to
a row from the plane's mode: normal, scroll and medium planes get logical
0..199, while overscan, fullscreen and full-raster medium planes get physical
0..279. Calling `setOverscanBuffer()` therefore never shifts a raster.

```zig
// apps/zig/scenes/replicants_garfield.zig
var copper_tables: [2]zg.copper.Table = undefined; // module scope: the scene owns the tables
// in init():
fb.setPalette(palette);
copper.install(fb, &.{ RASTER_INK, LOGO_INK }, &copper_tables, .{}); // slot 0, slot 1; seeded from the palette
// each frame:
const bars = copper.visible(fb, 0); // *[200]u32, visible line 0 = physical row 40
bars[k] = colour.toRGBA();          // copper.table(fb, slot) is the full 280-row table
```

Pass `.{ .flicker = true }` to also open every border from the same handler. It
registers at `OVERSCAN_MAGIC_X`.

**`zg.blit`**: clipped, signed-coordinate blits. The call clips once and runs
the inner loop without bounds checks.

`Dst` is the destination view:
- `Dst.plane(fb)` uses the plane's real stride and size, in any mode.
- `Dst.buffer(buf, w)` wraps a scratch buffer.
- `.window(x, y, w, h)` narrows either one to a clip rectangle and moves the origin to its corner.

`blit(dst, src, part, dx, dy, key, ink)` copies `part` of `src` (all of it when
`part` is null) to `(dx, dy)`, skipping pixels equal to `key`. Ink modes:

| Ink | Writes |
|---|---|
| `.copy` | the source pixel |
| `.flat` | one fixed index |
| `.offset` | the source pixel plus a base |
| `.lut` | `lut[p]` |
| `.row` | one index per destination row |
| `.pattern` | the pattern image's pixel at that position (canvas `source-atop`) |

```zig
const hole = blit.Dst.plane(fb).window(SCROLL_X_ST, SCROLL_Y_ST, MASK_W, MASK_H);
blit.blit(hole, font_img, cell, gx, TEXT_Y_ST, 0, mask_ink); // gx may be negative
```

**`fb.openBorders(.all | .top_bottom)`**: `setOverscanBuffer()` plus a flicker
HBL at the magic column. `.all` flickers every line; `.top_bottom` flickers only
the border bands, as MAXI does. It replaces the plane's HBL handler, so combine
borders with rasters through `copper.install(..., .{ .flicker = true })`
instead. Every enabled overscan plane needs its own call.
`fb.hblLinesArePhysical()` reports which line numbering the plane's handler gets.

**`fb.setOverscanScrollPlane(w, h)`**: an overscan plane backed by a
bigger-than-window buffer, so the full 400x280 window pans with `setScroll(x, y)`
— hardware scroll with the borders open (`apps/zig/scenes/automation442.zig`).
Register the flicker HBL yourself (`zg.OVERSCAN_MAGIC_X`, `zg.flickerAllHbl`):
`openBorders` allocates its own 400x280 buffer and would undo this. No per-line
fine scroll in this mode — `renderPlaneOverscan` does not re-read `HSCROLL`.

**`zg.obj.parseWire` + `zg.wireframe`**: 3D line objects. `parseWire` reads a
`.obj` at COMPTIME: `v x y z` vertices (kept exactly as written, no recentring)
and `l a b c ...` polylines, each consecutive pair one edge. Only the arrays the
scene references reach the cart. `wireframe.Camera` holds the camera,
projection and screen matrices; `project` runs your model transform, then
camera → projection → divide by w → screen → truncate, the op order the old
scenes used, so migrated scenes render byte-identical frames.

```zig
// apps/zig/scenes/empire.zig
const logo = zg.obj.parseWire(@embedFile("../assets/obj/empire_logo.obj"));
var vertices = wf.vec4s(logo.verts.len, logo.verts); // module scope, w = 1
// in update():
self.cam.project(&vertices, &self.projected_vertices, self, rotateXY); // fn (*Demo, Vec4) Vec4
// in render():
wf.drawEdges(fb.getRenderTarget(), &logo.edges, &self.projected_vertices, 1, shapes.drawLine);
```

`wf.rotateXYZ(v, ax, ay, az)` is the common model step: one matrix per axis.

## 7. Overscan / the physical framebuffer

`zigos.physical_framebuffer` is a direct view of the machine's output buffer. The
sanctioned way to reach the borders ("fullscreen") is `setResolution(.truecolor)`
+ a border HBL, which opens the overscan legitimately. Writing
`physical_framebuffer` directly (as `music_debug`'s scroller does for its border
spill) is an **out-of-ABI escape hatch** — it works only because memory is not
sealed, and it is not guaranteed by the ABI. Prefer the resolution/HBL mechanism.

## 8. Audio players

Players are open ZigOS code that drive the sealed chips. These ship today (MP3, XM, HIP, KT and SAP are in docs/guide/MUSIC.md):

- **SNDH** — the tune's own 68000 replay code, run on the emulated 68000 driving the
  sealed YM2149 (subtunes: `tune` counts from 1, 0 = default). The preferred format.
- **MOD** (`ModPlayer`) — ProTracker 4-channel `.MOD`, drives the Paula channels. It starts at
  ProTracker's 125 BPM; `zg.requestModBpm(name, bpm)` starts it at another tempo, for a replay
  whose default differs (TRSI TRANSARCTICA's Falcon replay: 123). Only `M.K.` / `M!K!` / `4CHN` /
  `FLT4` files load; a 6CHN / 8CHN one is refused and counted (`libs/zig/players/mod_format.zig`).
  A game's sound effects play OVER a MOD: `zg.sfxPlay(pcm, rate, loop)` borrows the song's
  quietest channel until the effect ends, `zg.sfxStop(loop_only)` gives it back, and
  `zg.ymWrite(reg, val)` puts a PSG note on the YM, which a MOD leaves idle, and
  `zg.requestModVolume(gain)` (0..1, after `requestSong`, same frame) turns the song's own
  channels down under them, never the effect's; each MOD load starts at 1.0 (docs/guide/MUSIC.md,
  "Sound effects over a MOD").
- **SID** (`SidPlayer`, 7 Nov 2026) — a Commodore 64 **PSID** (`.sid`, from HVSC): the tune's 6502
  code and the SID on cRSID (Hermit's light engine, `libs/c/crsid`), 22.05 kHz mono, on the four
  Paula channels (a high and a low byte a side, as MP3). BARD runs cRSID natively; the page runs the
  same C in machine-audio.wasm. `tune` is the subtune (from 1, 0 = the file's default). An **RSID**
  (a real C64 program, digi tunes) is refused: "RSID not supported" (it would cost ~2x BARD). By
  name (`zg.requestSong("x.sid")`) or from the cart's own disk
  (`zg.requestSongBytes(bytes, .sid, subtune)`, as a C64 port loads its tune). SID TEST shows both.
- **VGM** (`VgmPlayer`, 21 Nov 2026) — a Mega Drive / Genesis **VGM** (`.vgm`, or gzipped `.vgz`): our own
  YM2612 + SN76489 (`libs/c/vgm`, MIT), 26.6 kHz stereo, on the four Paula channels (a high and a low byte a
  side, as MP3). BARD runs the C natively; the page runs the same C in machine-audio.wasm. No subtunes: it
  plays from the top and loops where the file says. A file over ~960 KB, or with neither chip, is refused. By
  name (`zg.requestSong("x.vgm")`) or from the cart's own disk (`zg.requestSongBytes(bytes, .vgm, 0)`).
  VGM TEST shows both.
- **YM** (`YmPlayer`) — YM5!/YM6! register dump, writes the YM2149 registers. **Deprecated**: screens use the SNDH player; a dump is the last resort when no SNDH of the tune exists (see docs/guide/MUSIC.md).
- **raw sample** — streams 8-bit PCM on one Paula channel, the stream ring. Two ways to fill it:
  the cart feeds it itself, paced by its frame's dt (`zg.audioStreamStart(rate)`, `zg.audioFeed(bytes)`,
  `zg.audioStreamStop()`), or it hands the whole sample over once (`zg.samplePlay(pcm, rate, loop)`,
  `zg.sampleStop()`) and the audio side plays it on its own: the audio thread in the browser, the sound
  CPU (BARD) on the board. A `samplePlay` sample is read while it plays, so it stays put until it stops
  (ST Replay's ALTernate O/P switches between the two: `apps/zig/scenes/st_replay_play.zig`).
- **stereo stream** (system table 1.27, `libs/zig/audio_stereo.zig`) — two rings of 32 KiB, Paula
  channel 0 panned hard left and channel 1 hard right, started on the same sample at the same step:
  `zg.audioStreamStartStereo(rate)` (u32 Hz, 1000..50066; outside it nothing starts),
  `zg.audioFeedStereo(frames)` (INTERLEAVED signed-8-bit frames, L then R, as a stereo WAV's data; an odd
  last byte is not fed), `zg.audioStreamStop()` stops it. Pace it as the mono stream: a ring holds
  `zg.AUDIO_STREAM_RING` frames a side. The mono calls are unchanged.
- **the stream's sample counter** — `zg.audioStreamPlayed()`: the samples (frames) the stream, mono or
  stereo, has played since its start, wrapping u32; 0 with no stream or no sound (a stub, a sim, the page
  before sound is on). The sound's own clock for a demo timeline
  (`zigdemo.clock` `.samples = .{ .rate, .fed = played, .fill = 0 }`). Rendered, not heard: the board runs
  a lead (~67 ms) ahead of the speaker, the page one output buffer; the page's value is the worklet's last
  report (every 512 samples, ~12 ms).

They run on the audio thread and are swappable — add your own by driving the same
chip ABI (see HW_API.md §5). The active player's mode + per-channel scopes are
mirrored back into `zigos.audio_mode` / `zigos.scopes` / `zigos.ym_regs` so scenes
can visualise the sound (as `music_debug`'s oscilloscope does).

A scene asks for a tune by name with `zg.requestSong(name)` / `zg.requestSongTune(name, n)`;
C and Rust carts use `apps/c/zigmachine_music.h` / `apps/rust/zigmachine_music.rs`, which
export the same four functions the host polls. A request LOADS the tune (the chip is
silenced, the 68000 RAM cleared); for a game's sound effects `zg.sndhCall(name, d0)` runs
the playing SNDH's INIT again with `d0` instead, nothing reloaded, every call of a frame
in order (`zm_sndh_call` / `sndh_call` in C / Rust). A song the cart holds in its OWN memory (a
file it read off its disk through the drive, `zg.disk.read`) plays with
`zg.requestSongBytes(bytes, .sndh | .sap | .xm | .hip | .kt | .sid | .vgm, tune)` (an XM's tune is its start BPM): the host copies the image when it drains the
frame (sfx queue op 8) and loads it as it loads a named one; `zg.stopSong()` stops it (SysInfo's
SOUND page, `apps/zig/scenes/sysinfo/sound_play.zig`). The full guide, with formats, rules and the
headless checks, is `docs/guide/MUSIC.md` (also rendered into `site/ZIGMACHINE_GUIDE.html`).

## 8b. Files on C: and A: (KOS GEMDOS)

A cart's own `.zmd` is read with `zg.disk` (flat, by name). Files in folders, on the SD card's `/HD`
(C:) or on a FAT floppy in drive A, are read with TOS's GEMDOS calls, from the module `kos_gemdos`
(not part of ZigOS: it is KOS's, `rom/kos/gemdos_cart.zig`; carts and SDK carts may import it):

```zig
const gemdos = @import("kos_gemdos");
const dos = gemdos.dos();
const h = dos.Fopen("C:\\PICTURES\\WAVES.PI1", 0); // a handle >= 6, or a TOS error < 0
if (h >= 0) {
    _ = dos.Fread(h, buf.len, &buf); // whole reads of >= 4 KB go straight into buf
    _ = dos.Fclose(h);
}
var dta: gemdos.Dta = .{};
dos.Fsetdta(&dta);
var r = dos.Fsfirst("C:\\PICTURES\\*.PI1", 0);
while (r == 0) : (r = dos.Fsnext()) {} // dta.name, dta.length (little-endian), dta.attrib
```

Read-only in this phase; never per frame (a request is ~0.5 ms on the board). The calls, names, costs
and the C binding (`kestrel_gemdos.h`, and `/C/...` for POSIX): `docs/os/KOS_GEMDOS.md`.

## 8c. MP3 streams (system table 1.11)

A cart plays an `.mp3` by **reading it and feeding its bytes**; the sound side decodes them
(`libs/zig/players/mp3.zig`: pvmp3, Apache-2.0, integer only: on BARD on the board, in the AudioWorklet on
the page) onto the four Paula channels, a high and a low byte a side. While an MP3 plays the channels are
the player's: **no Paula sound effect plays**.

```zig
zg.mp3Ctl(.start, 0);                       // a fresh stream: feed from the file's first byte (ID3 tag and all)
zg.mp3Feed(chunk);                          // at most zg.MP3_FEED_MAX (32 KiB) a call
const free = zg.MP3_RING - (fed -% zg.mp3Status(.used)); // never feed more than this
zg.mp3Ctl(.end, 0);                         // the file's end: the last frames play out, then the state is 3
zg.mp3Ctl(.pause, 1);                       // 0 resumes; .stop silences it
const w = zg.mp3Status(.word);              // bits 0-1 state (0 idle 1 playing 2 paused 3 ended), 4-7 rate
                                            // (1 32 kHz, 2 44.1, 3 48), 8 stereo, 16-23 errors, 24-31 underruns
```

- **Flow control is the cart's**: it knows what it fed, `.used` says what the player took; bytes fed past
  the 64 KiB ring are dropped (and counted). The status answers a frame or two late (the page's worklet,
  BARD's mailbox): right after a start, assume the player used nothing. `.frames` (x 1152 / rate) is the
  time played; `.load` is BARD's load over the last second of renders in per mille (0 where nothing measures it).
- **Output**: 44.1 kHz streams are **bit-exact**: each side is the decoder's sample `>> 1` (two 8-bit Paula
  channels carry exactly 15 bits: `fpga/tests/hilo_probe.py`), so 6 dB under full scale. 32 and 48 kHz
  are converted to 44.1 linearly (not bit-exact). A true 16-bit out waits for a CHORUS 16-bit PCM mode.
- **Cost on the board**: a 128 kbps 44.1 kHz stereo stream is ~35 % of BARD (`docs/hardware/studies/MP3_BARD_STUDY.md`);
  the cart pays one 32 KiB `Fread` (~0.5 ms) every second or two.
- 0 from every status: no MP3 player on this host (a table older than 1.11 refuses the cart).
- The worked example is the MP3 PLAYER tools cart (`apps/zig/scenes/mp3_player.zig`): C:\MUSIC through
  KOS GEMDOS, a 32 KiB chunk at a time.

## 8d. The BARD queue: SID live and AY (system table 1.12)

`zg.bard` (`libs/zig/bard.zig`) is a ring of **timed commands** from the cart to the sound side (BARD on
the board, the AudioWorklet on the page) and a ring of **events** back, both in the cart's own memory. The
cart writes and never waits; the host takes the commands once a frame (on the board BARD reads them in DDR
itself) and writes back what it took, the sound side's position and the events. Its first device is
**SID live**: cRSID with no tune, whose SID the cart writes register by register, as a C64 player does.

```zig
const bard = zg.bard;
if (!bard.open(6144)) return;                 // the lead (samples): the latest a command may arrive. false: no queue here
while (bard.due(k * 882)) : (k += 1) {        // a 50 Hz replay on the sound side's clock: 882 samples a tick
    if (bard.room() < 32) break;              // a whole tick or none (a full ring refuses, counted in dropped())
    if (k == 0) _ = bard.sidReset(0, .mos6581); // a fresh SID (PAL), 6581 or 8580: silent until the first
    _ = bard.sidWrite(k * 882, 0x18, 0x0F);   // $D400 + reg, at the cart's sample t
    _ = bard.mark(k * 882, row);              // an event back when the sound side reaches t (24-bit arg)
}
while (bard.pollEvent()) |e| { ... }          // e.t, e.kind (.mark .reset .resync .dropped), e.arg
bard.close();                                  // or any song request, or the next cart
```

- **Time**: `t` is the cart's own 44.1 kHz sample clock (the Paula queue's rule, HW_API 5): the first batch
  plays `lead` samples after it arrives, and every command keeps its distance to it. A write lands at the first
  22.05 kHz engine sample at or after its stamp, on every host. A batch that arrives late re-anchors the clocks
  and sends a `.resync` event. `bard.position()` is the sound side's position on the cart's clock (a frame or
  two old); `due(t)` is `t < position() + lead`.
- **Overflow**: a full cart ring refuses the command (`dropped()`); a full player queue (1024) drops the rest of
  a batch and sends `.dropped`; events the cart did not read in time (16), or more than three in a board frame,
  are counted in `eventsLost()`. Nothing blocks.
- **Ownership**: the queue's open stops every player; the SID player plays only the cart's writes (mode 1, the
  Paula channels, like a `.sid`). A song request, `stopSong` or the next cart ends it.
- **Cost on the board**: see `docs/hardware/FPGA_SOUND_CPU.md` (Effects, "the BARD queue").
- The worked example is BARD SID (cart 124, `apps/zig/scenes/bard_sid.zig`): a three-voice Zig tracker
  (`bard_sid/tune.zig`), a beat flash from the marks.

**AY** (13 Nov 2026): the queue's second device, up to eight AY-3-8910 / YM2149 chips (`libs/c/ayumi`, the
model ChipNomad's tracker uses), rendered at the queue's own 44.1 kHz in **stereo**: a write lands on its sample
exactly. One device an open: the first `sidReset` or `ayConfigure` picks it and the other's commands are refused.

```zig
_ = bard.ayConfigure(0, 0, 2_000_000, true);  // chip 0 fresh at t 0: 2 MHz, YM levels (false: AY). Silent until this
_ = bard.ayStereo(0, 0, 30, 100, 170, true);  // A, B, C at k / 200 (0 left .. 200 right), equal-power
_ = bard.ayGain(0, 0, 19661);                 // Q15 in the mix (32768 = 1, the default; ChipNomad uses 0.6)
_ = bard.ayWrite(t, 0, 8, 15);                // register 8 (A's volume) of chip 0 at t; 13 re-triggers the envelope
```

C carts write the same ring (`apps/ports/chipnomad/kestrel_bard.cpp`): addr = `0xA000 + chip x 16 + reg` (14
configure, 15 the pans), `0xA080 + chip` the gain (`libs/c/ayumi/zm_ay_bank.h`).

**FM** (24 Nov 2026, HW 1.20.0, `zg.caps.has(.bard_fm)`): the queue's third device is the **VGM engine's own
YM2612 + SN76489** (`libs/c/vgm`), under the tune the VGM player plays. The cart **owns** some channels (sound
effects, an engine note); the tune keeps the others. `zg.bard.fm` (`libs/zig/bard_fm.zig`):

```zig
const fm = zg.bard.fm;
if (!zg.caps.has(.bard_fm) or !zg.bard.open(3072)) return playWithoutEffects(); // a lead >= fm.LEAD_MIN (1024)
_ = fm.own(t, fm.SFX_DEFAULT);                // FM 5-6, PSG tone 3 and the noise from t; the tune keeps FM 1-4 + PSG 1-2
_ = fm.patch(t, 5, &engine_patch);            // 30 writes: four operators, algorithm, pans
_ = fm.freq(t, 5, 3, 600);                    // block, F-number (A6 then A2: the cart's own latch)
_ = fm.key(t, 5, 0xF);                        // the four operators keyed on (0 off)
_ = fm.tone(t, 2, 254, 3);                    // PSG tone 3 at a period, attenuation 0..15
zg.requestSong("race.vgm");                   // the tune: with the device open a VGM load keeps the queue
_ = fm.tuneStop(t);                           // the tune stops at t (zg.stopSong would end the queue too)
```

- **Ownership**: a write to a channel the cart does not own is refused (false here, counted by the device).
  The tune's writes to an owned channel are kept aside and put back when the cart lets it go (`own(t, 0)`);
  the cart's own state is put back after a tune load resets the chips. 0x22-0x27 (LFO, timers, channel 3's
  mode) and 0xA8-0xAE stay the tune's; the DAC (0x2A, 0x2B) is FM 6's. Each side has its own A4-A6 latch and
  PSG latch, so a cart pair never takes the tune's high byte or channel.
- **Time**: the device takes a write ahead of time and applies it at the engine frame (26.6 kHz) its stamp maps
  to, in the order written, the same on every host whatever its render size, if it arrives at least ~430
  samples before its stamp (the output stage reads 256 engine frames ahead): use a lead of >= `fm.LEAD_MIN`.
  Later writes apply at once (`late`, counted). Marks come back at their sample, as on the other devices.
- **Opening**: the first FM write hands the queue to the VGM player; a VGM playing when the queue opens keeps
  playing; a VGM loaded with the device open (or no device picked yet) plays under the queue, in the song RAM
  below the queue's block (`audioSongCapacity` shrinks by 88 KB while the queue is open). Any other song, or
  `stopSong`, or the next cart ends the queue.
- C carts: addr = `0xC000 +` 0x000 / 0x100 + reg (the YM2612's ports), 0x200 (a PSG byte), 0x300 (the owned
  mask: FM n = bit n, PSG n = bit 8 + n), 0x301 value 0 (the tune stops).
- The worked example is the racer (cart 160, `apps/zig/scenes/racer/audio.zig`, `sfx.zig`); proof
  `apps/harness/fm_sfx_check.mjs`.

## 8e. BARD jobs: a coprocessor for non-music work (system table 1.24)

`zg.bard.job` (`libs/zig/bard_job.zig`) hands **jobs** to a server outside the cart's frame: on the board
BARD, the sound CPU, between its audio renders; on the page the loader, after the cart's frame; anywhere
else (the native host, the harnesses, ZIGGY with no BARD) the cart serves them itself, at once. The
kernels are ONE Zig source (`libs/zig/bard_jobs/`): the cart's wasm and BARD's firmware (rv32i + Zmmul)
build the same code, so a job writes the same bytes wherever it ran and `scene_hash.mjs` cannot tell.

```zig
const job = zg.bard.job;
const where = job.open(.coprocessor);         // .ziggy when no coprocessor answers here (once, or to switch A/B)
const t = job.post(.xform, &.{ n, a, b, morph, xform, out }); // inputs written BEFORE; returns a ticket
...                                           // the frame goes on: draw the previous answer
job.wait(t);                                  // or job.done(t) (non-blocking); then job.result(t).result / .cycles
```

| op | arguments (cart addresses, word-aligned) | result |
|---|---|---|
| `zx0` | src, src len (a `ZX0!` container), dst, dst cap | bytes written |
| `xform` | n, shape A, shape B (`Point` x n), morph t 0..256, `Xform`, out (u32 x n: shade << 24 \| offset, or `OFF`) | points on screen |
| `particles` | n, state in, state out (`Particle` x n, apart), `Physics`, out (u32 x n), frame (the respawn seed) | respawned |
| `crc32` | src, len, log2 chunk (2..16), out (u32 a chunk: zlib's CRC-32) | the CRC-32 of the chunk CRCs |

The rules (the COPRO cart, cart 130, teaches them on screen):

- **Everything a job reads is written before `post`; nothing it writes is read before `wait`.** On the board
  BARD takes a job only once its `seq` (written last) is in DDR, and `wait` drops ZIGGY's write-through
  D-cache once BARD has answered.
- **Double-buffer**: post frame N+1's job, draw frame N's answer. A job never runs twice on its own output
  (particles go state A -> state B), so a server that stalls can be replaced by ZIGGY.
- **At most 8 jobs in flight** (`SLOTS`): `post` waits for the oldest past that.
- **No divide, no float in a job**: BARD is rv32i + Zmmul. Projections go through a reciprocal table the
  cart builds at init (`Xform.ztab`), bounces through a multiply and a shift.
- **What never to offload**: anything small (the handover costs a slot write and a D-cache drop), anything that
  needs a divide or f32 per item, or an answer needed in the same frame it is asked for (`wait` then spins).
- **A server that never answers** (0.5 s on the board): `wait` gives the block back and the cart serves the
  rest itself, from the first job not answered.

The block, one writer per word: 8 header words (magic `ZMBJ`, slots, head: the cart's), then 8 slots of 16
words: op, seq (the cart's, last), done (the server's, last), err, cycles, result, 10 arguments. On the board
see `docs/hardware/FPGA_SOUND_CPU.md` ("BARD jobs").

## 8f. VU1 jobs: PEREGRINE's geometry core (system table 1.31, capability bit 9 `vu1`)

`zg.vu` (`libs/zig/vu_job.zig`, docs/hardware/studies/PEREGRINE_VU.md): a second RISC-V core (rv32im + ZM-X) that runs a
cart's jobs on the cart's own memory, at the cart's own offsets. The cart ships the VU's program on its own disk (a ZVU
file: `zg.vu.Header`, then the image linked at the VU's 0x4000_0000), reads it into a 4 KiB aligned buffer of
`Header.footprint` bytes, and opens it; then each frame:

```zig
if (zg.vu.present() and zg.vu.open(hdr)) { // once: the program runs on the VU
    // frame N: wait for job N-1 (one job in flight), rebuild the job, kick it, draw N-1's answer, free it
    while (zg.vu.done(kicked) == 0) {}
    _ = zg.vu.kick(&job);
    kicked += 1;
    drawLastAnswer();
    zg.vu.free(kicked - 1);
}
```

- `present()`: the capability word has `vu1`. **No software host sets it** (the browser, the native host, KESTREL): every
  op answers 0 there, and the cart serves its jobs itself, from the source the program was built from (same bytes).
- `done(k)` answers 1 once k jobs are answered (the board's firmware drops ZIGGY's D-cache then), 0 while not, 2 if the
  VU faulted: take the job back and serve it.
- The firmware refuses a program window or a job outside the cart's memory, and a kick while a job is unanswered.
- The worked example is Kestrel Racing's key F8 (`apps/zig/scenes/racer/vupath.zig`, `vuremote.zig`; its program
  `apps/zig/racer_vu_serve.zig`, built by `tools/racer/vu_program.sh`).

## 9. Build & run

```
export PATH="$HOME/.local/zig/0.16.0:$PATH"
zig build -Drelease=true -Dwasm     # -> docs/{machine-video,demo,machine-audio,demo-audio}.wasm
cd docs && python3 -m http.server 3333   # open /sealed.html  (hard-reload after rebuilds)
```

You only ever rebuild `demo.wasm` / `demo-audio.wasm` (your code). The
`machine-*.wasm` binaries are the sealed hardware — you receive them, you don't
compile them.
