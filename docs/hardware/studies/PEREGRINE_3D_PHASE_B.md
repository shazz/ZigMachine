# PEREGRINE 3D unit, phase B: S2, CHISEL as the rasterizer (R85 improvement 6)

Started 29 Nov 2026 on `feat/peregrine-3d`, after phase A settled the gate (PEREGRINE_3D_PHASE_A.md section 6: the
racer's fill is 83-95 % CPU edge walk and larger than its transform). Each step is RTL behind a SocParams switch
(KESTREL's CHISEL unchanged), a machine model, and a cart path asked for by a capability bit.

## 1. Step 1 (29 Nov): the polygon span generator

`fpga/rtl/blitter/zm_blit_poly.v`: a convex polygon (3-9 Q4 vertices) to flat spans, **bit-exact with the racer's
emitter** (`apps/zig/scenes/racer/poly.zig`, the code its CPU fill and AFFINE sink share today): the strict top
and bottom, one exact `@divTrunc` an edge (radix 2), the wrapped `<< 4` and the +-2^26 clamp, the start step's
low 32 bits, the [left, right) pixel-centre rule, the clip rows and width. Standalone: step 2 feeds the AFFINE
walker from its span stream, so the racer's flat spans (and Gouraud as `du` over a palette ramp, affine
texture as per-span `u0, v0`) need no CPU edge walk.

- **Proof**: `fpga/tests/test_rtl_polyspan.py` (in `make test`): 2 x 4,000 polygons (hulls of both windings,
  the racer's quads, slivers, flat tops, points, 1/16-row edges 70-500 px wide for the clamp, off every side,
  six clip windows) span for span against the emitter itself (`tests/polyspan_ref`), with backpressure; 7
  mutants (row bias, span bias, slope clamp, start step, the vertex wrap, the divide's sign, the width clip),
  each caught (`ZM_RTL_BREAK=1`).
- **Cost** (OOC xc7z020, 9 ns, routed): **820 LUT, 629 FF, 5 DSP, 0 BRAM, WNS +0.319 ns**.
- **Speed**: an edge 40 clocks (the divide 34), a span 3 clocks: the test scripts run 4,000 polygons /
  127,000 spans in 0.99 M clocks. The city at R 8 (~830 kept polygons, ~15,400 rows a frame, frame_cost) is
  ~0.19 M CHISEL clocks [e], running beside ZIGGY, against the 1.39 Mc of CPU walk the board measured in F.
- Next: step 2, the stream into `zm_blit_tex` behind a POLY op (a polygon list in cart RAM, the queue's
  descriptor), the machine wasm model (the same emitter), the racer's AffineSink switched by the capability
  word; then a radix-4 divide (edges 22 clocks) if the board shows setup-bound frames.

## 2. Step 2 (29 Nov): POLY, a CHISEL op

- **The op** (HW 1.21.0, `COMMAND` 8, capability bit 8 `chisel_poly`; BLITTER_HW_SPEC §4.8): a list of 40-byte
  polygon records in cart RAM; `zm_blit_tpoly` streams them from the list FIFO into `zm_blit_poly`, whose spans
  drive the AFFINE walker (`zm_blit_tex`) with the texel `(colour, 0)`. One CHISEL op replaces the racer's CPU edge
  walk and its span records.
- **KESTREL: the same logic, not a byte-identical netlist.** `zm_blit` parameter `POLY` (SocParams `chisel_poly`,
  preset `PEREGRINE_SYS111_POLY`); without it the LiteX instance gets no parameter, so the SoC plumbing adds
  nothing (KESTREL's generated `.xdc`/`.ys`/build script byte for byte, the `.v` modulo LiteX's hierarchy comment
  order; both generated with the new RTL). The RTL itself changed (two new files in the blitter list, POLY paths
  tied to constant 0, the start bit masked): POLY = 0 synthesises to 4,255 LUT / 2,883 FF (b59cc2ff: 4,257 / 2,883),
  and the POLY = 0 testbench runs every pre-POLY CHISEL script against the machine. Equivalent by test, not by
  netlist.
- **Cost** (OOC xc7z020, 9 ns, placed and routed): CHISEL POLY = 0 **4,114 LUT / 2,885 FF / 0.5 BRAM / 24 DSP,
  WNS +0.542**; POLY = 1 **5,040 LUT / 3,583 FF / 0.5 BRAM / 29 DSP, WNS +0.393** (the worst path is TRIANGLE's,
  not POLY's): **+926 LUT, +698 FF, +5 DSP** for the op.
- **Software**: the machine draws POLY (`machine/blitter_poly.zig`, the emitter's walk, checked span for span
  against `poly.zig` by `tests/polyspan_ref`), `zg.chisel_poly.fill()`, and the racer's key `P`, Shift+P (first `/`, which a French AZERTY keyboard never sent through glass; polysink.zig: the
  kept polygons as records, shadows and smoke still through the AffineSink after a flush and a sync).
- **Proof**: `racer_poly.mjs` (in the racer gate): POLY = the CPU fill byte for byte at the 16 poses (and their
  pins) and in a race frame with the pack, capabilities off falls back to AFFINE; `test_rtl_blitter.py` with a
  POLY script (600 ops, 300 POLY) RTL = machine in its fast, random and deep memories, POLY's 6 mutants, each caught (three first tries were equivalent and replaced: the walker already skips rows outside the clip, the generator already ends spans at the clip's right edge, and the start is gated on the count), the
  POLY = 0 build on every other script; `test_rtl_polyspan.py` as in step 1.
- **What F becomes [e]** (not measured: no board run with POLY yet). The city at R 8 (frame_cost's CSV: 827
  polygons, 13,629 spans, 177,274 pixels) cost F = 1.47 Mc on the board with AFFINE, of which 1.39 Mc was the CPU
  walk. With POLY the CPU writes 11 words a polygon (~0.03 Mc) and waits at the fill's last sync, so F is CHISEL's
  time: the setup (~180 clocks a polygon: ~0.15 M) overlaps the walker, which draws at about 4 clocks a pixel
  (zm_blit_tfetch's figure for the pixel unit: ~0.71 M) plus 3 clocks a span (~0.04 M). **F(POLY) ~0.7-1.0 Mc
  against 1.47**, a saving of ~0.5-0.8 Mc (~15-20 % of the city's frame). The fill then becomes CHISEL's
  pixel rate, not setup: the next lever is the pixel path (its DDR writes), which is where phase A's on-chip
  memories come in.
- **Why opt-in, not the racer's default yet**: the board firmware does not clear capability bits (ABI_RULES §5:
  every board reports every bit), so a KESTREL card would think it has POLY and draw nothing; and POLY cannot hand
  back the span and pixel counts the bench's CSV reports. Both are one line each once `fpga/cycles/bcaps.c`
  (feat/peregrine-f64) clears bit 8 on a CHISEL without POLY.
- **Next**: the board (Matt): a `PEREGRINE_SYS111_POLY` bitstream, the racer with `P` (then `/`) on the city and a race, F
  against AFFINE; then Gouraud (`du` over a ramp) and affine texture in the record (a 2nd record format), the
  z-buffer and texture pages (PEREGRINE_3D_PHASE_A.md section 4).

## 3. On the board, 29 Nov

PEREGRINE combined bit A (111.1 MHz, bitstream md5 `2ed2f3a7`), RACER POLY 32X on DXBAY, the same paused frame,
read off the racer's OSD (hud.zig, units of 100 us: F fill, C collect, A the cars and smoke pushed, frame the sum):

| | AFF (CPU fill) | POL |
|---|---|---|
| F | 103 | 49 (−52 %) |
| C / A | 131 / 92 | 131 / 92 |
| frame | 353 | 299 (−15 %) |
| fps | 25.9 | 30.1 |

- A lighter part of the track: 35 → 42 fps (+20 %).
- The pictures are identical (AFF and POL; in the browser `racer_poly.mjs` pins them equal byte for byte).
- **Conclusion**: with POLY the frame is now ~75 % geometry (C + A), so the next 3D lever is transform / collect:
  S1 (a ZM-X dot3), then the VUs (PEREGRINE_3D_UNIT.md), not more fill.
- The POLY key moved from `/` to `P` (Shift+P) the same day: glass maps the US-QWERTY key positions, so on Matt's
  French AZERTY keyboard `/` never reached the cart.
