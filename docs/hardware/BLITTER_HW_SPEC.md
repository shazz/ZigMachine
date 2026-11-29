# ZigMachine — Blitter Hardware Spec

Status: **v1 IMPLEMENTED** (2026-09-05). Original proposal 2026-08-22. Companion
to `HARDWARE_SPEC.md` (the sealed video/audio machine) and `HW_API.md` (the ABI).

> **v1 implemented** — register block in `machine/sdk/memmap.zig` (base `OFF_BLIT`
> `0x80`), sealed engine in `machine/blitter.zig`, `hwBlit()` export, open wrapper
> `libs/zig/blitter.zig` (`Blitter.fill/clear/line/triangle/bob`), demo scene
> `apps/zig/scenes/blitter_demo.zig` (a rotating filled-vector cube, ~60fps, proven
> in `sealed.html`). Ops live: **FILL** (solid + halftone), **BLIT** (3-source
> minterm + colour-key cookie-cut + DESC), **LINE** (Bresenham + minterm),
> **TRIANGLE** (deterministic odd-even scanline fill), plus `CYCLES` readback and
> `CLIP`. **Deferred to v2:** raw area fill (`CON.IFE`/`EFE`) and the async/DMA
> cycle-budgeted mode (§6). `TRIANGLE` currently uses a self-contained scanline
> rasteriser rather than the LINE-mask + area-fill two-pass of §4.4.
>
> **1.4.0 (2026-09-13): sources may live in cart RAM.** `CON2.SRC_ABS` (§2, §3)
> lets channels A/B read absolute addresses in the cart window, the video region
> or the ROM window, range-checked per blit. Before it, every BASE was an offset
> from `HW_VIDEO_BASE`, so a cart's own assets (which live below it) could only
> be blitted after copying them into VRAM.
>
> **1.5.0 (2026-09-20): FILL joins the rest.** `CON2.FILL_MT` makes `FILL`
> combine through `MINTERM` like `BLIT`/`LINE`/`TRIANGLE` (§4.2), so a patterned
> XOR or OR fill is finally possible; `CON2.HALFTONE_EN` says a halftone is
> active because the program says so, not because the machine found a non-zero
> row, so an ALL-ZERO pattern means density 0 (every pixel `BG_COLOR`) instead of
> "no halftone". Both are opt-in: with the bits clear, `FILL` writes the colour
> straight and the pattern is sniffed, exactly as before 1.5.0.

Goal: give the sealed machine an oldskool **blitter** — a fixed-function 2D
drawing coprocessor the open ZigOS/effects drive through memory-mapped registers.
It accelerates the primitives cracktros live on: **cookie-cut bob blits**,
**block copy/fill**, **line drawing**, and — the demoscene money shot — **filled
2D vectors** (triangles/polygons) via hardware **area fill**.

Heritage: the **Amiga blitter** (Agnus), not the ST one. The ST BLiTTER was a
decent masked block-mover with a halftone and 16 logic ops; the Amiga blitter is
the one demos were *built on* — three source channels + one destination, **256
logic minterms**, barrel shifters, a **line mode**, and an **area-fill mode** that
made filled-vector glenz objects practical. That is the model here (recast for
this machine's chunky pixels). See "Authenticity" (§8).

---

## 1. What it is (and isn't)

The blitter draws into the **logical framebuffers** — the same chunky 8-bit
palette-index planes the video machine composites (`HW_API.md` §2). So it is a
**chunky 8bpp blitter**: one byte = one pixel = one palette index.

That is the deliberate departure from the Amiga, which is **planar** — its blitter
shovels 1-bit bitplanes, which is *why* it needs barrel shifters (to position a
sprite to an odd pixel inside a 16-bit word) and per-word masks. With a whole byte
per pixel, sub-word alignment vanishes: a "shift" is just a byte X offset, and a
"mask" is a per-pixel **colour key**. Everything else about the Amiga model — the
A/B/C→D channel structure, the 256 minterms, line mode, area fill — carries over
and is what makes this worth building.

It is a **drawing accelerator for the open layer**, sealed so its exact rules
(minterms, fill parity, line tie-breaks, clip) are fixed hardware demos rely on
bit-for-bit. Effects call it during `frame()`; it writes the LFBs; the video
machine composites LFBs → physical framebuffer as usual.

```
demo.frame(dt):  set blitter registers  ->  hwBlit()  (sealed: rasterise into an LFB)
                 ... repeat per primitive ...
then, per plane:  hwRenderPlane(i)       (sealed: composite LFB -> PFB)
```

Integration: the blitter lives **inside `machine-video.wasm`** (same thread and
shared memory as the framebuffers it draws into). One new export, `hwBlit()`,
executes the command in the register block. ZigOS drives it; no new host wiring.

---

## 2. Addressing model (forward-compatible with the VRAM video model)

Every channel reads/writes pixels by **base + stride** (Amiga "pointer + modulo"),
matching the shifter video model (`HARDWARE_SPEC.md` §12, Option B):

```
pixel(x, y) address = BASE + y * STRIDE + x        (one byte per pixel)
```

- Today's fixed 320×200 plane: `BASE = LFB(plane)`, `STRIDE = 320`.
- VRAM/stride model: `BASE`/`STRIDE` are whatever the coder allocated (e.g. a
  400-wide fullscreen buffer). No blitter change needed.

Four channels, each with its own `BASE`/`STRIDE` (the Amiga's four DMA channels):
**A**, **B**, **C** (sources) and **D** (destination). Any can point at any plane
or an off-screen scratch buffer, so you can blit plane→plane, cookie-cut a bob
over a background, or accumulate a fill mask off-screen.

**Where BASE points (since 1.4.0).** By default a BASE is an offset in the video
region. With `CON2.SRC_ABS` set, `A_BASE`/`B_BASE` are **absolute** linear
addresses, so a source can be a cart's own RAM: an `@embedFile` sprite sheet, a
scratch buffer, a ROM-window image. The Amiga's blitter could only reach chip
RAM; this one reads anything a program may hold, and the sealed side checks it:
the whole `W×H` source rectangle must lie inside **one** readable window (cart
RAM `[0x100000, 0x400000)`, the video region, ROM RAM `[0x600000, 0x800000)`; HW 1.13.0's map),
or the BLIT draws nothing. `D_BASE` is always a video-region offset: the blitter
reads where a program may, and writes only video memory.

---

## 3. Register map (blitter register block)

Offsets within a dedicated blitter block in the video hardware region (base fixed
by `hw/sdk/memmap.zig`). Word/long fields little-endian.

| Offset | Name | Type | Meaning |
|---|---|---|---|
| `0x00` | `COMMAND` | u8 | op run on `hwBlit()`: 0 NOP · 1 BLIT · 2 FILL · 3 LINE · 4 TRIANGLE |
| `0x01` | `MINTERM` | u8 | logic function `LF` — the 256-way truth table of A,B,C (see §5) |
| `0x02` | `CON` | u8 | control: bit0 `USEA` bit1 `USEB` bit2 `USEC` (channel enables) · bit3 `KEY_EN` (colour-key cookie-cut) · bit4 `IFE` (inclusive area fill) · bit5 `EFE` (exclusive area fill) · bit6 `DESC` (descending copy) · bit7 `CLIP_EN` |
| `0x03` | `STATUS` | u8 (ro) | bit7 `BUSY` (see §6) |
| `0x04` | `COLOR` | u8 | foreground index (FILL/LINE/TRIANGLE, halftone FG) |
| `0x05` | `BG_COLOR` | u8 | halftone / fill background index |
| `0x06` | `COLOR_KEY` | u8 | index treated as transparent (the chunky "mask", when `KEY_EN`) |
| `0x07` | `CON2` | u8 | control, second byte: bit0 `SRC_ABS` (1.4.0 — A/B BASE are absolute addresses, range-checked, see §2) · bit1 `FILL_MT` (1.5.0 — `FILL` combines through `MINTERM`, §4.2) · bit2 `HALFTONE_EN` (1.5.0 — `HALFTONE` is active by declaration, not by sniffing, §4.2) |
| `0x08` | `A_BASE` `A_STRIDE` | u32,u16 | channel A source (mask/data) |
| `0x10` | `B_BASE` `B_STRIDE` | u32,u16 | channel B source (image data) |
| `0x18` | `C_BASE` `C_STRIDE` | u32,u16 | channel C source (background) |
| `0x20` | `D_BASE` `D_STRIDE` | u32,u16 | channel D destination |
| `0x28` | `W` `H` | u16×2 | blit width/height in pixels (BLIT/FILL) — the Amiga `BLTSIZE` |
| `0x2C` | `X0` `Y0` | i16×2 | dst pos (BLIT/FILL) · line start · triangle v0 |
| `0x30` | `X1` `Y1` | i16×2 | line end · triangle v1 |
| `0x34` | `X2` `Y2` | i16×2 | triangle v2 |
| `0x38` | `CLIP_X` `CLIP_Y` | u16×2 | clip rect origin (`CLIP_EN`) |
| `0x3C` | `CLIP_W` `CLIP_H` | u16×2 | clip rect size |
| `0x40` | `HALFTONE[16]` | u16×16 | 16×16 1-bit pattern; bit set → `COLOR`, clear → `BG_COLOR` |
| `0x60` | `CYCLES` | u32 (ro) | estimated cost of the last op (see §6) |

`MINTERM` is the Amiga `BLTCON0` LF byte verbatim; `CON`'s `IFE`/`EFE`/`DESC`
mirror `BLTCON1`'s fill and descend bits. `A/B/C/D_BASE`+`STRIDE` are the Amiga
`BLTxPT` pointers + `BLTxMOD` modulos.

---

## 4. Operations

All ops honour `MINTERM`/channel enables (`FILL` only with `CON2.FILL_MT`, §4.2),
the clip rect (`CLIP_EN`), and framebuffer bounds. Coordinates are signed; off-screen geometry is clipped.

### 4.1 `BLIT` — three-source block transfer / cookie-cut bob
Combine enabled sources A,B,C into D over a `W×H` rect, `D = MINTERM(A,B,C)` per
pixel. The canonical **bob** (cookie-cut): A = the sprite's mask, B = the sprite
image, C = the background under it, minterm `0xCA` = `(A & B) | (~A & C)` — "draw
the image where the mask is set, else keep background." The chunky shortcut:
enable only B with `KEY_EN` and the machine skips `B == COLOR_KEY` (a one-channel
cookie-cut, no separate mask plane). `DESC` copies bottom-up/right-left for safe
overlapping moves (smear/feedback trails).

### 4.2 `FILL` — solid / halftone rectangle
Fill the `W×H` rect at `(X0,Y0)` in D with `COLOR`, or — when a `HALFTONE`
pattern is active — the 16×16 tile selecting `COLOR`/`BG_COLOR`. Fast clears and
classic dithered/halftone shading. (A degenerate BLIT with only the constant path.)

Two bits in `CON2` (1.5.0) widen it, both **opt-in** so that a program written
against 1.4.0 renders identically:

- `CON2.FILL_MT` — the filled value is channel **B** and the destination is
  channel **C**, so `D = MINTERM(0, src, D)`: `0xCC` (`MT_B`) is the plain fill,
  `0x66` XORs the pattern in (and out again next frame), `0xEE` ORs a halftone
  into what is already on the plane. With the bit clear `FILL` ignores `MINTERM`
  entirely — it did until 1.5.0, and callers left the register stale.
- `CON2.HALFTONE_EN` — the `HALFTONE` pattern is active because the program said
  so. With the bit clear the machine decides by looking for a non-zero row
  (pre-1.5.0 behaviour), which makes an all-zero pattern mean "no halftone" —
  backwards for a density ramp, where level 0 must paint every pixel `BG_COLOR`.
  The bit applies to `TRIANGLE`'s halftone too. To turn a halftone off, clear the
  pattern.

### 4.3 `LINE` — Bresenham line mode
Draw `(X0,Y0)`→`(X1,Y1)` in `COLOR` (or halftone stipple — the Amiga line
"texture"), combined via `MINTERM` (use `0x3C`/XOR for reversible wireframe and
for laying **fill-mask edges**). Octant Bresenham with a fixed, documented
tie-break so lines are deterministic. This is the Amiga blitter **line mode**.

### 4.4 Area fill + `TRIANGLE` — the filled-vector path
Filled polygons on the Amiga are two blits: **draw the edges** (line mode, XOR,
one boundary pixel per scanline) into a mask, then **area-fill** (`IFE`/`EFE`)
which sweeps each scanline left→right toggling an inside/outside carry at every
boundary pixel and filling the interior. That parity fill — not a scan-converting
rasteriser — is how glenz/vector objects were filled, and it is exact for any
(even concave, self-touching) outline.

This machine exposes both:
- **Raw area fill** via `CON.IFE`/`EFE` on a `BLIT`/`FILL` over a region whose
  boundary you drew with `LINE` — the authentic Amiga two-pass technique.
- **`TRIANGLE`** as a sealed convenience that does exactly that internally
  (rasterise the 3 edges + parity fill, fixed **odd-even** rule), so the common
  case is one call. Convex/concave polygons: the open layer lays edges with
  `LINE` (XOR) then issues one area-fill — hardware fills any outline.

> Keeping tessellation/ordering/backface policy in open ZigOS while the machine
> owns the fill *rule* is the sealed-machine ethos: the hardware guarantees the
> parity fill; the demo decides the mesh.

### 4.5 `AFFINE` (6, HW 1.11.0) — textured spans: Mode 7, rotozoom, textured polygons
The SNES's Mode 7 with its HDMA table, generalised the way Fable's ISA study asked
(`docs/hardware/studies/KESTREL_NEXT_ISA.md` §2): CHISEL walks a **list of spans** it reads itself,
`SPAN_COUNT` spans of 24 bytes at `SPAN_BASE` (absolute, 4-aligned, the whole list in cart
RAM or the ROM window):

| byte | field | |
|---|---|---|
| 0 | `x0` i16, `x1` i16 | pixels `[x0, x1)` of row `y` |
| 4 | `y` i16, 0 u16 | |
| 8 | `u0` u32, `v0` u32 | 16.16, two's complement |
| 16 | `du` u32, `dv` u32 | per pixel |

Pixel `x` of a span reads the **texture** texel `(u >> 16, v >> 16)` with
`u = u0 + (x - x0)*du`, `v = v0 + (x - x0)*dv` (mod 2^32). The texture is channel A:
texel `(U, V)` at `A_BASE + V*A_STRIDE + U` (relative, or absolute with `SRC_ABS`), `U` and
`V` wrapped by `U_MASK`/`V_MASK` (power-of-two textures: a repeat) or, with
`CON2.TEX_CLIP`, not drawn past them; the `(U_MASK+1) x (V_MASK+1)` texture must lie in one
readable window. The texel is B of the minterm, `D = LF(0, texel, D)`; `KEY_EN` skips
`texel == COLOR_KEY`; the clip and `D` as for every op; `CYCLES` = pixels written.
A Mode 7 floor is a span a row (the per-row matrix of HDMA is the per-span `u0, v0, du,
dv`); a rotozoom the same with rows stepped by the CPU; a textured polygon a span per row
it covers, scan-converted by the CPU (`zg.fx3d`/`texspan`), so CHISEL owns the texel reads
(the D$-miss-bound part of the loop on ZIGGY).

### 4.6 `MAP` (7, HW 1.11.0) — a texel per pixel from a map: tunnels, lenses
The `W x H` box at `X0, Y0` (clipped, ascending). Pixel `(i, j)` reads the u16 at
`B_BASE + j*B_STRIDE + 2i` (absolute, even, in cart RAM or the ROM window): `u` its low
byte, `v` its high byte; then `U = u + U_OFF`, `V = v + V_OFF` (mod 2^16, before the masks)
and the texel as `AFFINE`'s. `U_OFF`/`V_OFF` are `X1`/`Y1`: a tunnel is a fixed map and an
offset moved every frame.

Registers (all in the block's words 0..23, so a QUEUE descriptor can set them): `U_MASK`
`0x0E` and `V_MASK` `0x16` (the strides' high halves), `SPAN_BASE` `0x18` and `SPAN_COUNT`
`0x1C` (`C_BASE`/`C_STRIDE`: channel C is always the destination), `U_OFF`/`V_OFF` = `X1`/`Y1`.
Lists and maps must sit where CHISEL never writes (cart RAM, ROM window), so their reads
never wait for the op's writes; a texture over the destination orders the op.

### 4.7 Mirror, collision, raw area fill (HW 1.11.0)
- **`CON2.MIRROR_X` / `MIRROR_Y`** (bits 3, 4; `BLIT`): the sources are read flipped, column
  `W-1-i` / row `H-1-j` for the destination's pixel `(i, j)`: sprite flips from one sheet,
  kaleidoscopes. A mirrored source never takes the "walk never reads behind itself" shortcut
  of §10.2 (its offset to the destination is not constant).
- **`CON2.COLL_EN`** (bit 5, every op): writing a pixel over a non-zero destination byte sets
  `BLIT_COLL` (`0xE6`) bit 0, which stays set until the program writes the byte (C64 / Amiga
  `CLXDAT`, the Lynx's collision buffer). The machine sets it as it draws; CHISEL keeps a flag
  for the kick and the firmware ORs it in (`cycles/bchisel.c finish`). It reads the destination
  of every pixel, so the op runs at the speed of one that reads C.
- **`CON.IFE` / `CON.EFE`** (bits 4, 5; `BLIT` and `FILL`): the Amiga's area fill, chunky. Each
  row, in the walk's order (`DESC`: right to left), keeps a carry per bit of the index (the
  eight bitplanes), starting at all ones with `CON2.FILL_CARRY` (bit 7, the Amiga's `FCI`), else
  0, at the row's first visible pixel; every value written `r` toggles it. `IFE` writes
  `carry | r` (edges included), `EFE` the carry after the toggle, `carry ^ r` (the trailing
  edge left out); `IFE` wins when both are set. A keyed pixel neither writes nor toggles. The
  fill runs over the clipped box: an edge outside the clip does not count. Filled vectors of
  any outline: `LINE` the edges (`MT_XOR_BC`, one pixel a row) into a plane, then one `BLIT`
  in place (`USEC`, `MT_C`) with `IFE`.

### 4.8 `POLY` (8, HW 1.21.0) — convex polygons scan-converted in CHISEL (PEREGRINE's S2, R85)
`SPAN_COUNT` polygons of 40 bytes at `SPAN_BASE` (absolute, 4-aligned, the whole list in cart RAM or the ROM
window, as AFFINE's): byte 0 `n` (3..9; any other count draws nothing), byte 1 the colour, a 0 u16, then nine
`(x, y)` i16 vertices in Q4 (1/16 px; the first `n` are used). Each convex polygon is scan-converted exactly as
Kestrel Racing's emitter (`apps/zig/scenes/racer/poly.zig`, `machine/blitter_poly.zig`): row `y` is covered where
its centre `y + 0.5` falls inside, a span is the pixels whose centre lies in `[left, right)`, each edge is walked
from its upper end with one exact slope (`@divTrunc`, `<< 4` wrapped, clamped to +-2^26), rows outside the clip's
`[y0, y1)` and pixels from its right edge on are not made. Each span is then AFFINE's with `u0 = colour << 16`,
`v0 = du = dv = 0`: the texel `(colour, 0)` of channel A's texture (a 256-texel palette row draws the colours),
through the minterm, the key, the clip and `CYCLES` as AFFINE. Only in a CHISEL built with `POLY = 1`
(`zm_blit_tpoly` + `zm_blit_poly` feeding `zm_blit_tex`'s walker; SocParams `chisel_poly`); with `POLY = 0` (KESTREL)
`COMMAND` 8 is an unknown op and draws nothing, so carts ask capability bit 8 first. Cost (xc7z020, 9 ns, routed):
+928 LUT, +698 FF, +5 DSP over the `POLY = 0` CHISEL; an edge takes 40 clocks (the divide), a span 4 before the
walker draws it.

---

## 5. Minterms (`MINTERM` — the 256 logic functions)

`D = LF(A, B, C)` per pixel: the 8-bit `MINTERM` is the truth table of the three
source bits, applied across all 8 bits of the chunky index. This is the Amiga's
signature — any boolean combination of three sources in one pass. Useful values:

| MINTERM | D = | Use |
|---|---|---|
| `0xF0` | A | copy A |
| `0xCC` | B | copy B (plain image blit) |
| `0xAA` | C | copy C (dest unchanged) |
| `0xCA` | (A & B) \| (~A & C) | **cookie-cut bob** (A=mask, B=image, C=background) |
| `0x6C` | B ^ C | XOR draw (reversible) |
| `0xEA` | (A & B) \| C | additive over background |
| `0x00` / `0xFF` | clear / set | fast constant fills |

A ZigOS enum names the handful demos actually use; the raw byte stays exposed for
the clever ones. (The chunky twist: minterms act per-bit on the palette *index*,
so they're plane-mix/palette-cycle tricks as much as compositing.)

---

## 6. Start, BUSY, and cost

Wasm memory writes don't run code, so ZigOS sets registers then calls the sealed
export:

```zig
hwBlit() void   // execute COMMAND; sets STATUS.BUSY during, clears it after
```

Execution is synchronous (returns when done); `BUSY` is for symmetry with real
hardware and a future async mode. After each op the machine writes `CYCLES` — an
estimated cost (≈ pixels touched + per-line setup, in the spirit of Amiga blitter
timing) so a demo can budget against a raster/VBL the way it would on metal. The
estimate is fixed hardware, so budgets are portable.

> v2: an **async / DMA** mode where `hwBlit()` queues and the machine drains
> against a per-frame cycle budget, exposing real "blitter didn't finish this
> frame" behaviour and CPU/blitter overlap. Out of scope for v1.

**KESTREL's lazy wait (2026-10-19, board only).** On the board `hwBlit()` spins until
CHISEL is done: ~450 cycles of fixed latency even for an 8x8 op, plus ~1 cycle a byte.
A cart may opt out of the spin with `BLIT_ASYNC` (region `0xE4`, u8; ZigOS
`chisel_async.setAsync`, `Blitter.setAsync`, `ZigOS.blitAsync`): `hwBlit()` then returns
as soon as CHISEL has started, and the wait moves to the next point that needs it: the
next `hwBlit`, a sync (a NOP `hwBlit`: `chisel_async.sync`, `Blitter.sync`,
`ZigOS.blitSync`), any ROM call, a disk read, the RAM arena's alloc/mark/release, the end
of `frame()` and of each HBL handler (`fpga/cycles/bchisel.h`, `fpga/tools/host_gen.py`
`GETTERS`). The getters do not wait: `hwVideoBase`, the `hwRam*`/`hwRomRam*` sizes,
`romScratchLen/Ptr`, `deskDir*` touch no memory, and a check on every call cost a cart
that calls them in its inner loops 10 % of its frame rate on the board. The cart promises not to read or write an op's destination
(or overwrite its source) before that sync, ZigOS's own CHISEL clears and copies
included. `CYCLES` of a lazy op lands at its sync. The machine never reads `BLIT_ASYNC`
(its blitter is synchronous), so the browser's pixels cannot change; on the board the
registers a cart stores while CHISEL runs wait in the tap bank (§10.1) and reach the
next op, never the running one (`tests/test_chisel_async.py`).

**QUEUE (HW 1.8.0): many small ops for one `hwBlit()`.** `COMMAND` 5 runs a list of op
descriptors the program stored in the QUEUE ring (`OFF_BLIT_QUEUE`, 512 u32 words above
the BEAM table, outside `REGION_BYTES` so no blit writes it), from word `Q_START` (u16,
block `0xE8`) for `Q_COUNT` words (u16, `0xEA`). A descriptor is a header (bits 0..23: a
mask of the block's words 0..23, i.e. offset / 4, that follow; bits 24..31: the op's
`COMMAND`), then the words of the mask, lowest first. The ops run on a **working copy** of
the block taken at the `hwBlit()`: each descriptor's words land in it (word 0: `MINTERM`
and `CON` only; the strides: their low 16 bits) and stay for the descriptors after it;
`COMMAND` 0 only sets words; `COMMAND` 5 inside a list is an unknown op. The block itself
is left as it was, except `CYCLES` = the **sum** of the ops' costs. Refused (`CYCLES` 0,
nothing drawn) unless `1 <= Q_COUNT` and `Q_START + Q_COUNT <= 512`; a descriptor cut
short by `Q_COUNT` ends the list unrun. The machine runs the list at once
(`machine/blitter_queue.zig`); on KESTREL CHISEL runs it from its own copy of the ring
while the cart goes on, so a QUEUE is always lazy there, with the lazy wait's sync points.
ZigOS: `zg.blit_queue.Queue` (`op`, `set`, `fill`, `kick`, `flush`) keeps the ring in
two halves, stores a word only when the list does not hold it yet, and never writes the
block; its contract is that a queued op's pixels are only drawn for sure after `flush()`.
`apps/harness/blitter_queue_check.mjs` holds the machine to "a list draws what its ops draw one
by one".

---

## 7. ZigOS wrapper (the open side)

`hw/sdk/hardware.zig` gains `hwBlit()` + the register offsets; open ZigOS wraps
them so effects never touch raw registers:

```zig
// zigos/blitter.zig (open) — sketch
pub fn fill(fb: *LogicalFB, x: i16, y: i16, w: u16, h: u16, color: u8) void;
pub fn bob(dst: *LogicalFB, dx: i16, dy: i16, src: *LogicalFB, sx: i16, sy: i16, w: u16, h: u16, key: u8) void;
pub fn line(fb: *LogicalFB, x0: i16, y0: i16, x1: i16, y1: i16, color: u8, mt: Minterm) void;
pub fn triangle(fb: *LogicalFB, v0: Vec2, v1: Vec2, v2: Vec2, color: u8) void;
pub fn polygon(fb: *LogicalFB, verts: []const Vec2, color: u8) void; // edges + one area-fill
pub fn setHalftone(pattern: [16]u16, fg: u8, bg: u8) void;
```

`dots3d.zig` / `shapes.zig` (the existing filled-vector effects) move onto
`triangle()`/`polygon()`, becoming demonstrations of the blitter and getting the
fixed hardware fill for free.

---

## 8. Authenticity — how it maps to the Amiga blitter

| ZigMachine blitter | Amiga blitter |
|---|---|
| `A/B/C/D_BASE` + `STRIDE` | four DMA channels `BLTxPT` + `BLTxMOD` |
| `MINTERM` (256) | `BLTCON0` LF byte — the 256 minterms |
| `CON.IFE`/`EFE` area fill | `BLTCON1` inclusive/exclusive fill — **filled vectors** |
| `LINE` mode | `BLTCON1` LINE bit — Bresenham line mode |
| `CON.DESC` | `BLTCON1` DESC (descending) for overlapping copies |
| cookie-cut minterm `0xCA` / `KEY_EN` | the classic bob blit (mask/data/bg → dest) |
| `HALFTONE[16]` | — (borrowed from the ST BLiTTER; the Amiga used C/patterns) |
| `CYCLES` readback | blitter timing / `BLTBUSY` budgeting |

**Deliberately dropped** (planar-only machinery): barrel shifters (`ASH`/`BSH`)
and word masks (`BLTAFWM`/`BLTALWM`) — sub-word bitplane alignment, meaningless at
one byte per pixel. Their purpose (odd-pixel masked bob blits) is just an arbitrary
`X` offset + `COLOR_KEY` here.

---

## 9. Open questions / decisions

- **Fixed blitter base inside the video region**, documented in
  `hw/sdk/memmap.zig`, consistent with the video registers.
- **Sync vs. async / DMA overlap.** v1 synchronous + `CYCLES` estimate; the async
  cycle-budgeted mode (real "blitter overran the frame", CPU/blitter parallelism)
  is the strong v2 for demos that want to feel the metal.
- **Area-fill parity vs. a scan-rasteriser for `TRIANGLE`.** Recommend the Amiga
  parity fill (exact for concave/self-touching outlines, authentic) with a fixed
  odd-even rule; document it so shared edges are gap/overlap-free.
- **Sub-pixel vertices.** v1 integer (crisp, cheap); v2 fixed-point vertices if
  glenz objects shimmer, same fill rule.
- **Gouraud / textured triangles.** Out of scope — a later, different machine.
  This blitter is flat-fill + halftone + minterms, true to the era.
- **Depends on nothing.** The base+stride addressing works under both today's
  fixed planes and the VRAM/stride shifter model, so this doesn't block on §12/B.

---

## 10. FPGA implementation

Status: **standalone RTL, proven equal to the machine** (2026-10-03). `fpga/rtl/blitter/`,
top `zm_blit`. The oracle is `machine/blitter.zig` itself, run natively and unchanged.
**On the board SoC in simulation since 2026-10-04** (`fpga/soc/zm_blit_soc.py`, HP2
via `zm_blit_hp.py`, the start through an M-only window from the firmware's
`hwBlit`, `fpga/cycles/bblit.c`; z7 build `--blit`): see the ADR of that date in
`docs/project/DECISIONS.md`.

### 10.1 Blocks

| File | What |
|---|---|
| `zm_blit_regs.v` | the register block of §3 in two banks: the **tap bank** (a LUT RAM) takes every store the way the CPU writes the region (word index, byte enables), also while `BUSY`, so it always equals memory's block; the **op bank** (flops) is what the engine reads, loaded only by `zm_blit_q`. `COMMAND` written non-zero is a kick (its upper bits carry a QUEUE's range); `CYCLES` restarts at each kick and adds every op's cost; `STATUS` and `CYCLES` are the only reads. The op bank's `HALFTONE` lives in LUTRAM (four 8-deep byte lanes) with a flag a byte ("last loaded non-zero"), which is both its reset and the pre-1.5.0 sniff |
| `zm_blit_q.v` | the sequencer: at every kick the tap bank copied into the op bank (24 clocks; `BLIT_WINDOW` holds a read until it is over, the firmware's barrier after GO), then the op, or a QUEUE's descriptors one after the other from the ring (a 512-word block RAM fed by the CPU's stores to `OFF_BLIT_QUEUE`), each op run to its end before the next header |
| `zm_blit_chk.v`, `zm_blit_clip.v` | what `execute()` checks before it draws: the clip rectangle, `opBox`, `destInRegion`, `BlitSetup.load` (zero size, the source rectangle in the region or in ONE readable window). A refusal means "draw nothing, `CYCLES` = 0". A short serial walk: the box one vertex a clock, then ONE source check unit for A, then B (windows, span, the overlap test of §10.2) |
| `zm_blit_blit.v`, `_line.v`, `_tri.v` | the sequencers: geometry in, pixels out (x, y); the core picks the B colour (COLOR, or the halftone's bit at the pixel), the minterm and the channel flags once for all. One box walker serves BLIT and FILL (FILL: no source, no `DESC`). BLIT walks the clipped box ascending or `DESC`; LINE is the Bresenham of the machine with its `e2` tie-break; TRIANGLE is `crossSpan` bit for bit, its two live edges walked by `_twalk.v` (a Bresenham walk on the floor, no divider: 10.4) |
| `zm_blit_px.v` | the pixel unit and the **only** owner of the memory ports: reads the channels the minterm depends on (a minterm that ignores A, B or C never reads it, which cannot be seen), computes `D = LF(A,B,C)` per bit, writes one byte; a keyed pixel is not written and not counted. Pipelined: its issue stage requests a pixel's reads and moves on, each read tagged (slot, channel, byte lane) |
| `zm_blit_pxq.v` | the back of the pixel unit: up to 32 pixels whose reads are in flight (LUTRAM slots, answers land by tag), the head combined and written **in order**, through a one-word write buffer that sends consecutive bytes of a word as one strobed write |
| `zm_blit_core.v` | decode, the op FSM (`IDLE, CHK, RUN, DRAIN, FIN`), the one destination address generator `dlin + y*stride + x`, the `CYCLES` model |

`CYCLES` is the machine's: pixels written (BLIT, TRIANGLE), every step of the line
including the clipped ones, `W*H` for FILL (clipped pixels count), 0 when refused
or for an unknown command. A `NOP` leaves it alone.

### 10.2 The memory port

A master with **separate read and write ports**, the video RTL's valid/ready style,
sized for an AXI HP master behind it (`soc/zm_hp.py` is that bridge). Addresses are the
machine's linear byte addresses (the video region is `0x400000 + offset` since HW 1.13.0; SRC_ABS
sources are absolute); the SoC adds its DDR base.

| Port | Signals | Contract |
|---|---|---|
| Read | `rd_req_valid/ready/addr`, `rd_rsp_valid/data[31:0]` | one request per byte, taken on `valid && ready`, **any number in flight**; the aligned word comes back **at least one clock later, in request order**, no back-pressure; the byte lane is `addr[1:0]` |
| Write | `wr_req_valid/ready/addr/data[31:0]/strb[3:0]` | an aligned word with one to four strobes (bytes of one word combined); writes are taken in pixel order |
| Order | | **port order**: a read sees every write taken before it; a read and a write taken in the same clock count as the read first. The block never asks for a write while an earlier read of one of its bytes is unanswered |
| Settle | `wr_pending` | high until the memory has landed every write taken (an AXI B response); `BUSY` stays up until it falls, so "not busy" means "the pixels are in DDR" |
| CPU | `cpu_we`, `cpu_waddr[4:0]`, `cpu_be`, `cpu_wdata`, `cpu_raddr`, `cpu_rdata`, `busy` | the snoop style of `zm_video_regs`: writes are seen as the CPU's stores leave its store buffer; reads return `STATUS` (word 0, bit 31) and `CYCLES` (word 24) |

v1 was **one byte per access, one pixel at a time**: every read paid the whole HP
latency (~22 clocks), so any op that reads cost 25-37 clocks a pixel on the board.
Since 2026-10-10 the pixel unit is **pipelined** (`zm_blit_px` + `zm_blit_pxq`): the
reads of the next pixels are requested while earlier pixels wait for their data, up to
32 pixels and 32 reads in flight, and the bytes of one word leave as one write.

#### Ordering: when a read may run ahead of a write

A pixel's reads are issued before the writes of the pixels in front of it. That is
only allowed where the read **provably cannot alias** those writes; everything else
keeps the v1 order. The rule, per channel:

- **C** (the destination byte) never aliases an earlier pixel's write: an op never
  produces the same `(x, y)` twice (FILL/BLIT boxes, TRIANGLE spans one per scanline,
  Bresenham always steps) and the clip keeps `0 <= x < D_STRIDE`, so every pixel of an
  op writes its own byte. C reads always run ahead.
- **A and B** (BLIT sources) may alias: a BLIT over its own destination (a scroll, a
  smear). `zm_blit_chk` clears `ordered` for a used source when either holds:
  - *apart*: the source span `[base, base + (H-1)*stride + W)` and the destination
    **box's** span `[dlin + ey0*D_STRIDE + ex0, dlin + (ey1-1)*D_STRIDE + ex1)` share no
    byte (all linear, below 2^23 once the checks pass). Until 2026-10-31 the destination
    span started at the plane's base, so any source above the box in the same plane ran
    ordered (deltaforce, dbug paid ~28 clocks a pixel for it);
  - *never behind the walk*: with one row (H = 1) or the destination's stride, every
    source byte is its destination byte + `delta`, one constant (`delta` = source base −
    the address of the rectangle's (X0, Y0)), and the destination addresses only grow
    (ascending) or only shrink (`DESC`), since the clip keeps `x < D_STRIDE`. So
    `delta >= 0` ascending, or `delta <= 0` with `DESC`, never reads a byte an earlier
    pixel wrote, nor one a later pixel writes before the read: a scroll in the walk's
    direction runs at full speed even though it overlaps.
  Otherwise (`ordered`) an A/B read waits until every earlier pixel's write has been
  **taken by the port** (nothing in the queue, the head or the write buffer), which is
  v1's order. A false "may overlap" only costs speed; `blitter_tb`'s speed script bounds
  the clocks of each case (the oracle cannot see the order).
- **Writes never wait for reads** at the port: a pixel is written after its own reads
  and every earlier pixel's have come back (answers are in order), so no unanswered
  earlier read can cover its bytes. `blitter_tb` checks exactly that on every write.
- **On HP2** (`soc/zm_blit_hp.py`): AXI orders neither reads behind writes nor writes
  behind reads, so the bridge holds a read whose byte a write still in flight (taken,
  no B yet) covers, until that B; any other read passes the writes in flight. Writes
  are sent back to back, up to 8 without their B.
- Ops never overlap: DRAIN waits until the unit is empty and `wr_pending` is low.

#### Word reuse

The AFI accepts 8 reads per HP port at a time, so with one read per byte the
read-bound ops would stall at about 8 reads per HP latency. A channel whose byte lies
in the 32-bit word that channel fetched last is **not read again**: the pixel takes
its byte from that word, in pixel order (`zm_blit_px` P stage decides against
`lw_*`, `zm_blit_pxq` keeps the last fetched word per channel, `hw_*`). A row of `W`
bytes then costs `W/4` reads per channel. It is the same safety argument as above:
the word cannot have changed since it was read in port order, for C (no other pixel
of the op writes this byte) and for A/B when the op is not `ordered` (no write of the
op touches a source). Nothing is reused across ops: the reuse state clears whenever
the unit runs dry, which `DRAIN` guarantees between ops.

Not done (no register or result would change): AXI row bursts (one 16-beat read per
channel per row, a prefetch buffer) and 64-bit words (8 bytes per read instead of 4).
Both would cut HP transactions further; at 4 bytes a read the pixel unit's one pixel
a clock is the limit for every op but the 3-channel cookie-cut.

### 10.3 Sharing DDR with the video DMA

The video region lives in PS DDR (FPGA_STEPS: video on **HP1**, the cart CPU's RAM
on **HP0**). The blitter is a third master and takes **HP2**, behind a
32-bit-to-64-bit AXI3 bridge like `zm_hp.py`. No fabric arbitration is needed: the
DDR controller arbitrates the four HP ports, and the video DMA, the only real-time
master, gets the higher QoS / priority (the HP FIFOs and `video_hp_cfg` already exist for
that). The blitter's traffic is bursty and a late pixel only lengthens an op; a late
scanline is a visible tear. Ordering:

- CPU stores to the source pixels and to the register block leave the **same store
  buffer in order**, so the `COMMAND` snoop comes after every store before it;
- `BUSY` includes `wr_pending`, so a CPU load, a compositor pass or the next op after
  "not busy" sees every pixel;
- the machine's `hwBlit()` export becomes "write `COMMAND`, spin on `STATUS`": the same
  synchronous contract (§6) with a real `BUSY`.

### 10.4 Cost (Yosys `synth_xilinx`, xc7, before place and route)

`make -C fpga util` (block `zm_blit`): **2,596 LUT (14.8 % of the 7010), 1,340 FF,
0 BRAM, 8 DSP48**. By module: the checks 750 (a third of it the three range
checks), TRIANGLE 570 (the vertex muxes, the swap, the span clip, the divider), LINE
375, BLIT 220, the 256-bit halftone read 140, the clip 110, the register block 135 +
737 FF (the halftone is 256 of them), the pixel unit 120, FILL 105. Possible cuts if the
budget needs them: the halftone in LUTRAM (about -100 LUT, -256 FF), the check's
bounding box accumulated serially (about -100), an incremental edge walk for
TRIANGLE (faster too).

Vivado out of context, placed and routed at 100 MHz (`fpga/tools/vivado_ooc.sh`, 2026-10-11):
v1 2,173 LUT / 1,481 FF / 8 DSP, WNS +0.14 ns; pipelined 2,836 LUT / 2,031 FF / 8 DSP / 0 BRAM,
WNS +0.11 ns (the queue's slots and tags are LUTRAM). The worst paths were the
sequencers' `base + y*stride + x` (a subtract, a DSP and two carry chains) into the pixel
unit's first register: -0.45 ns in the full SoC with the FPU core (2026-10-11). Since then
no multiply sits between a sequencer and the pixel unit (`zm_blit_row`): each channel
(A, B, D) follows its sequencer's y, holding the row it is on and the next row in the
op's direction (every sequencer moves y by one at most per clock, one way per op), so the
pixel address is a compare, a 2:1 mux and one add of x. The first row's product is
computed in a free-running 3-clock setup pipeline from the check's box, which is final
three clocks before `go` reaches the sequencers: no clock is added to any op. Out of
context, placed and routed: 3,324 LUT / 2,466 FF / 8 DSP, WNS +0.19 ns (+0.11 before), the
worst paths now the check's box (`bx1`), not the addresses.

**The fold (2026-10-31, SOC_REVIEW F5).** Out of context, placed and routed, the same flow:

| | LUT | FF | DSP | WNS 100 MHz | WNS 125 MHz |
|---|---:|---:|---:|---:|---:|
| before (main b4d4f3b2) | 3,324 | 2,466 | 8 | +0.19 | -1.13 (LINE's `err` from the registers) |
| after | 2,996 | 2,254 | 13 | +0.19 | +0.21 |

Where it came from (synthesis with `FLATTEN=none`, an honest bill a module: 3,505 -> 3,156):
the check serialised (one source unit for A then B, the box one vertex a clock) 716 -> 597;
FILL folded into the BLIT box walker (-116 for the sequencer, fewer muxes in the core); the
halftone in LUTRAM -71 LUT and -224 FF. The check now spends DSPs where it spent LUTs (Vivado
absorbs its span adds into the products' post-adders): 13 DSP in all, 80 on the 7010. For
125 MHz, LINE's `dx`/`dy`/steps and the check's product operands are registered a clock
early (they are functions of registers that hold still while `BUSY`), and the pixel unit's
"no-op pixel" test is decided from registered answers for COLOR, BG_COLOR and 0, so the
halftone's LUTRAM read is no longer on the path into `zm_blit_px`.

**CHISEL v2 (HW 1.11.0, 2026-10-31).** Same flow, the whole block with every v2 op:
**4,276 LUT / 2,896 FF / 1 RAMB18 / 23 DSP, WNS +0.82 ns at 100 MHz, +0.29 ns at 125 MHz**
(main before the fold: 3,324 LUT, so +952 net; the fold paid for 329 of the 1,281 added).
Where the added LUTs went (the placed hierarchy, approximate where logic merged):

| op | blocks | LUT |
|---|---|---:|
| AFFINE + MAP | `zm_blit_tex` (walker, 3-stage texel pipe) 348, `zm_blit_tfetch` (list/map FIFO, credits) 293, `zm_blit_rdmux` | ~650 |
| QUEUE | `zm_blit_q` 193 + the tap bank in `zm_blit_regs` (~185), the 512-word ring (1 RAMB18) | ~380 |
| mirror, collision, area fill | the row walks' flips, the head's carry and collision test, C forced | ~100 |

Cuts not taken yet: the list/map FIFO at 16 words, the texel pipe's DSP for a power-of-two
stride shift.

**TRIANGLE edge walk (2026-11-08).** v1 divided each live edge on each scanline (a 32-clock
sequential divider, ~111 clocks a row). Now the vertices are ranked by y once, two Bresenham
walkers (`zm_blit_twalk`) follow the long edge and the short one, each keeping
e = dx * t mod dy with the floor's sign rule, and the divider and its DSP are gone. Same flow
(OOC, placed and routed), the whole block:

| | LUT | FF | DSP | WNS 100 MHz | WNS 125 MHz |
|---|---:|---:|---:|---:|---:|
| before (main 82fe2ac0) | 4,180 | 2,831 | 25 | +1.07 | +0.41 (4,194 LUT) |
| one divide pair an edge, then a remainder walk (not kept) | 4,158 | 2,912 | 25 | +0.75 | +0.24 |
| Bresenham walk (kept) | **4,111** | 2,885 | **24** | +0.70 | +0.20 (4,122 LUT) |

-69 LUT at 100 MHz, -72 at 125, one DSP (the roadmap's estimate was ~-100). Clocks a
triangle in CXXRTL (`fast` memory, `tests/blitter_trispeed.py`), v1 -> now: 10 rows (60 px)
960 -> 163, 50 rows 5,945 -> 1,949, 180 rows (20,890 px) 36,070 -> 21,674, a 150-row sliver
13,001 -> 1,003. The trade: an edge whose top is above the first visible row is walked down
to it, two clocks a hidden row: a vertex 3,000 rows up costs 26,540 -> 30,845; at -32,768
about 130,000 clocks (v1: the visible rows only, ~22,000).

### 10.5 Throughput

**Behind HP2 in the board sim** (`soc/hp_sim.py`: 20-clock first beat, 8 reads in flight per
port), `ZM BF` lines, CPU clocks per pixel including the per-call cost (start, spin, D-cache
flush, about 400 clocks a call), before (v1, one pixel in flight) -> after (2026-10-11):

| Op (where) | v1 | pipelined + word reuse |
|---|---|---|
| FILL `MT_B` (blitter cart, every mode) | 3.03 | **1.03** |
| keyed BLIT, 74x60 tiles x 80 (TILE), per candidate pixel | 23.7 | **0.89** |
| keyed BLIT, 320x1 rows x 200 (RUBBER), per candidate pixel | 30.0 | **2.2** (half of it per-call cost) |
| keyed BLIT, 26x20 x 121 (DELAY), per candidate pixel | 30.4 | **1.8** (idem) |
| TRIANGLE `MT_OR_BC` (blitter GLENZ), per pixel | 36.0 | **4.6** (v1's divider, 35 clocks per edge per scanline; the edge walk since 2026-11-08, 10.4) |
| TRIANGLE `MT_OR_BC` + halftone (tsl_hybridglenz, 39.5 K units) | 21.5 | **6.1** |
| BLIT, tsl_hybridglenz (66 small bobs) | 1.41 Mc a frame | **0.073 Mc** |

**In CXXRTL** (`blitter_tb deep`: reads 16-31 clocks late, ready 3 clocks in 4), clocks
per `CYCLES` unit: FILL 1.08, FILL_MT XOR 1.12 (v1 28.2), BLIT copy 1.12 (28.2), keyed 1.28
(31.9), cookie-cut A+B+C 1.76 (34.4), TRIANGLE `MT_OR_BC` 1.92 (28.7), `MT_B` 1.81 (v1's
divider). An `ordered` BLIT (a smear over its own destination) stays at the v1 rate,
29.1 (28.2): one pixel's read waits for the previous pixel's write.

### 10.6 Proof

`fpga/tests/test_rtl_blitter.py` (`make -C fpga check`): `tests/blitter_ref` runs
`machine/blitter.zig` natively on the register writes of a script over a 6 MiB
memory image mapped at the machine's own addresses; `tests/tb/blitter_tb.cpp` plays
the same script into the RTL behind ports that answer like a loaded DDR (ready 3
clocks in 4, reads 1 to 4 clocks late, `wr_pending` held 0 to 5 clocks, junk register
writes while `BUSY`). After **every** op the `CYCLES` readback, `STATUS` and a hash of
the whole 6 MiB must be identical. Scripts: a hand-written set of edge cases (zero
size, fully clipped, negative origin, lines along and one pixel off the clip edge,
degenerate triangles, the region and every window boundary at the byte, `DESC` over an
overlap in both directions) and randomised ops over every op, 12 minterm classes,
clip on/off, halftone declared / sniffed / all-zero, `SRC_ABS`, `DESC`, colour key,
stale registers, smears one pixel / one row behind on A and B, two ops back to back on
one word. Three memory modes: `fast` (1 clock), `random` (above), `deep` (reads 16-31
clocks late: dozens in flight); the testbench also fails any write taken over an
unanswered earlier read of its bytes. 45 break tests (`ZM_RTL_BREAK=1`) each break one
rule of the RTL (minterm index, clip off by one, the Bresenham tie-break, the triangle
edge rule, the floor division, `DESC`, the key, the halftone bit order, the region
check, a window top, `SRC_ABS`, register writes while busy, the byte lane, the `CYCLES`
model, a read passing an aliasing write, the overlap test without A or one row long, an
answer paired with the wrong read, a pixel leaving before its answers, bytes merged
across words, a word reused across ops / while ordered / stale, a first row computed
from the box before it settles, a row walk that ignores the direction or never moves...) and all are caught
(random memory first, `deep` if random missed). The HP2 bridge's ordering is
`tests/test_blit_hp_order.py`, with its two breaks. On the board SoC sim (`hp_sim`), the
blitter cart (10 frames and its GLENZ/RUBBER/TILE/DELAY modes), tsl_hybridglenz frame 12
(warped to the glenz) and replicants_emlyn hash equal to `scene_hash.mjs` and the native
host.

### 10.7 Limits

`CON.IFE`/`EFE` (area fill) stay reserved, as in the machine. The register block keeps
no read-back but `STATUS` and `CYCLES` (the region memory holds what was written).
TRIANGLE inputs whose `(bx-ax)*(y-ay)` overflows an `i32` are outside what the Zig
machine defines; the RTL does not model that wrap. Register writes while `BUSY` are
dropped (the machine is synchronous, so a program cannot make them).
