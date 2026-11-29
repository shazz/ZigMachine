# PEREGRINE VU1: the async geometry core (R85 improvement 6, phase C)

Started 29 Nov 2026 on `feat/peregrine-vu` (from origin/main 014e214f). Goal: take Kestrel Racing's geometry (the OSD's
C collect and A cars) off ZIGGY. The study is `PEREGRINE_3D_UNIT.md` (S3), phase A/B are `PEREGRINE_3D_PHASE_A.md` /
`_B.md`. [e] marks an estimate; everything else was measured.

## 1. The frame to beat (board, combined bit A, 111.1 MHz, DXBAY 32X race, paused, OSD in Mc)

| | AFF (CPU fill) | POL (CHISEL POLY) |
|---|---|---|
| F fill | 1.03 | 0.49 |
| C collect / A cars | 1.31 / 0.92 | 1.31 / 0.92 |
| frame (OSD) | 3.53 | 2.99 |
| fps | 25.9 | 30.1 |

With POLY, C + A = 2.23 Mc is ~75 % of the OSD frame, all on ZIGGY.

## 2. Profile: where C + A goes

**Model only** (`apps/harness/frame_cost.mjs` with the names twin, a paused DXBAY POL race frame off the local 32X disk,
not the board's own frame; C and A are not split separately). Its geometry regions sum to 2.26 Mc, close to the board's
C + A of 2.23, but 0.45 of that is mulsh billed as ROM calls, which the board runs as one op: the split below is the
model's shape, not a calibration:

| region (cart, Mc a frame) | Mc | what |
|---|---|---|
| project.build's vertex loop (xf.get inlined: cache test, vertex fetch, rotate, outcodes, guard, rcp, project, entry store) | 1.01 | ~4,300 vertex references a frame |
| the mulsh bodies of that loop (one ZM-X op each on the board; the model bills a ROM call) | 0.45 | |
| project.push (a 38-byte record + key + count) | 0.18 | ~670 polygons kept |
| collect's face loop (stamps, back-face cull) + face | 0.14 | ~880 faces |
| the rest of build (reject, the record, offScreen, key) | 0.11 | |
| cars: prep (model view, cull, floor keys: under.zig, faceKey) + emit/faces + wheel posing | 0.30 | 8 cars |
| clip.plane | 0.02 | a few clipped polygons |
| sort | 0.04 | |

So C + A is the vertex path (~65 %), the record path (~15 %) and cull / cars logic (~20 %); clip is negligible in a race.
The board probe of phase A put the pure arithmetic of the transform at 15-23 % of a frame; the rest of the vertex path is
the loop, the cache entries and the vertex reads.

**On the VU core** (section 4's netlist in Verilator, `fpga/tests/tb/dcache_tb.cpp`, 32-cycle read wait = a ~48-cycle D$
miss, the board's DDR): the racer's own code built rv32im (`apps/zig/scenes/racer/vubench.zig`), CITY at its 8 fixed
poses, R 8 (cycles; pose 0 also builds tilecull's spheres once per track and is left out):

| | plain rv32im | + ZM-X mulsh (custom-0) |
|---|---|---|
| transform kernel, a vertex (every vertex of the track) | 198-252 | **158-200** |
| collect, a pose (500-780 polygons kept, 1,400-1,950 faces, 1,900-2,700 vertices) | 1.04-1.46 M | **0.95-1.32 M** |
| collect a kept polygon | 1,750-2,200 | **1,590-2,000** (mean ~1,820) |
| collect a transformed vertex | 534-554 | **483-502** |
| sort | 32-38 k | 32-38 k |
| collect, read wait 0 instead of 32 (plain rv32im on `VexRiscv_I16w2D16w2`, not the VU netlist) | -10 % | |

- **Stores decide the bus design.** The core's D$ is write-through, so every store reaches the bus. ZM-X runs with the
  store held 2 cycles (the posted-store board's ~2.3 a store): collect +4 % (0.99-1.38 M); held 18 (a blocking DDR
  write, KESTREL before posted stores): collect **+80 %** (1.78-2.51 M), transform 197-237 a vertex. So the VU's port
  needs a posted-store buffer like ZIGGY's HP0 (soc/zm_hp_posted.py, 8 deep), or its write-heavy arrays (the vertex
  cache entries, the records) in the scratchpad.
- **Read latency is not the limit**: removing the DDR read latency altogether saves only ~10 % of collect. A scratchpad that
  holds the track would buy little; the cycles are instructions (~180 a transformed vertex on the plain core: 9 mulsh
  of mul + mulh + 3 shifts, outcodes, a clz in 5 compares and the Newton rcp, project).
- **Faster than ZIGGY on the same work [e]**: frame_cost on the cart at the same 8 CITY poses, R 8 (the very same kept
  polygon counts: 776, 563, 698, 743, 753, 502, 780, 568) estimates ZIGGY's visibility + collect at 1.67-2.35 Mc a pose
  (the wasm translated to rv32, mulsh as ROM calls left out), against the VU's 0.95-1.32 M: **~1.6-1.8x** by the model
  (the board's city flyby collect, 2.21 Mc for ~830 polygons, agrees in size). The board side of the VU path decides.
- **Bit-exact**: all 8 poses x 9 counts/CRCs (the transformed entries of every vertex; every kept record in sorted order
  with its key) equal the native host's build of the same source, plain and ZM-X.

## 3. Decisions

1. **What moves**: everything between the view and the fill: visibility, collect, far, the tyre smoke, the cars (prep,
   floor keys, faces, wheel posing) AND the sort. ZIGGY keeps the game (tick, AI, physics, HUD, the race FSM), the
   camera and car snapshots it posts, sky + backdrop, and firing the list. The brief said "ZIGGY keeps the sort"; the
   sort is 0.03-0.04 Mc, and done on the VU it lets the VU write the POLY list **in painter's order**, so CHISEL reads
   it directly and ZIGGY never copies the 11 words a polygon that polysink.zig copies today.
2. **Output**: CHISEL POLY records (`machine/blitter_poly.zig`, 40 bytes) in painter's order, plus a short break list:
   the indices of the shadow and smoke records, written with `n | 0x80` so POLY draws nothing for them. ZIGGY fires POLY
   over each range between breaks, syncs, and darkens / lightens the break record on the CPU (the AffineSink, as
   polysink.emit does now). A frame is one list + one break list.
3. **Async = one frame of latency** (the PS2 shape). On this frame order an async VU only gains if ZIGGY overlaps it, and
   nothing ZIGGY does after the tick can run before the geometry without changing the picture. So frame N's job is posted
   after tick N and drawn in frame N + 1, while the VU works and ZIGGY runs tick N + 1, the HUD and the fill of N. Every
   view-dependent pass lags with it (sky, backdrop, horizon, near plane, haze bands, shadow passes): the job carries
   them. Proof of the pixels: a paused frame is identical to the CPU path byte for byte (the same view every frame);
   the default path's pins never move (the VU path is opt-in by key).
4. **Same source, two compilations**: the VU runs the racer's own Zig (no ZigOS import in the geometry files) built
   rv32im ReleaseFast; the cart runs it as wasm. A comptime layout hash of every struct the job shares (Frame, Track,
   Entry, Rec, View, Face, the car model) is in the descriptor; a mismatch is refused and the cart serves the job itself.
   Every module global the path reads (`clip.near`, `project.shade/headroom`, `haze.*` incl. its tables, `hide.mask`,
   `carlod.*`, `carmodel.active`, `carview.posed_vs/fs`, `frame.ring`, the break knobs) travels in the job's knob block:
   the VU's copies are otherwise its own (LLVM folds a global the program never writes into its initial value).
5. **Fallback**: capability bit 9 (`vu1`, the next free one). Without it, or with a refused / late job, ZIGGY serves the
   same job inside its frame (the BARD-jobs rule: `libs/zig/bard_job.zig`), so the browser, the native host and a
   KESTREL card draw the same pixels as the board, one frame late in all of them.
6. **The VU's ISA**: rv32im + ZM-X v1 (vexgen `zmx`). The divider stays (clip.cut's i64 divide; BARD's `nodiv` would
   make it a ~400-cycle call). The 4-lane Q16 MAC is **not** built first: the transform kernel is ~35 % of collect on
   the VU and the MAC would remove the rotate's 9 mulsh + 6 adds (~25 of ~140 instructions); a clz (Zbb) would remove
   ~22 more. Together ~10-15 % of collect [e]. If it is built, its lanes must truncate each product >> 16 before the sum
   (`xform.get` sums `mulsh16` terms), not shift the summed products.

## 4. The core (built and measured)

`vexgen/gen.sh VuD16Dyn8SxZmxT:16384:2:16384:2:vu,dynpred,h8,shex,zmx,tcm` (new flag `vu`: modules prefixed `ZmVu_`):
BARD's Dyn8Sx shape (16 KB 2-way I$ and D$, dynamic prediction, the early shifter) with the divider, ZM-X v1 and the
tightly coupled data port at 0x9E000000 (ZmTcm.scala) for the scratchpad.

| OOC xc7z020, 9 ns (111.1 MHz), placed and routed | LUT | FF | BRAM tiles | DSP | WNS |
|---|---|---|---|---|---|
| ZmVu_VexRiscv (core alone, its caches) | 2,410 | 1,474 | 12 | 4 | +0.087 ns |

The core alone, its TCM and bus ports unconstrained: **the block is not timed yet**, and +0.087 ns is under the
project's +0.2 ns margin. Inside the SoC the fallbacks are `relaxpc` or the static predictor.

## 5. The SoC plan (not built yet)

- **Bus**: all four HP ports are taken (HP0 ZIGGY, HP1 video, HP2 CHISEL, HP3 BARD + PCM). The VU goes on the free
  **ACP** port (its own AXI path, no arbiter with anyone), or shares HP2 with CHISEL (then its list writes are ordered
  before CHISEL's reads on one port). ACP first; measured before the bitstream.
- **Map** (the VU's D-bus): [0, 32 MiB) = the cart's memory at the cart's own offsets (a base register adds the cart's
  DDR base), so the racer's pointers inside Frame / Track / the car model are valid unchanged; 0x40000000 = its program
  image in DDR (behind the I$; ~25 KB of geometry code + compiler_rt pieces: it does not fit the BRAM plan's 8 KB program
  memory, so the plan's program tiles become I$); 0x9E000000 = the 16 KB scratchpad (stack, the counting sort's 1,025
  buckets, tilecull's spheres, the haze tables); 0x9F000000 = its registers (doorbell, head, base, status, cycles).
  The bus is fenced to the cart window and its own image: the program is cart-supplied.
- **Coherence**: the VU's D$ is write-through; it drops its D$ when a job starts (the cart wrote its inputs) and its
  stores are posted on its port, so the job's `done` word is written after a fence. ZIGGY drops its D$ when it sees
  `done` (as BARD jobs do), and the POLY op starts only after that.
- **BRAM: a shortfall, the lead's call.** Core 12 tiles (I$ + D$) + scratchpad 4 = 16, against the ~6 the plan held
  for VU1 plus ~5 freed by BARD's D$ going back to 16 KB = 11, and the plan's margin was ~3 tiles. Options: an 8 KB D$
  (the measured read latency costs ~10 %), an 8 KB I$ (the geometry code is ~25 KB: to measure), or the z-buffer's 32
  tiles later (the first to drop in phase A's plan).

## 6. Prediction (DXBAY POL race, from the cycle counts) [e]

- ZIGGY with the VU: the OSD frame minus C + A: 2.99 - 2.23 = 0.76 Mc, plus ~0.1 Mc to post the job and fire the list,
  plus what runs outside the OSD (~0.7 Mc): **~1.5 Mc**.
- The VU: C + A at ~1.5x ZIGGY's speed: **~1.5-1.7 Mc**, plus the sort and the list (~0.1 Mc).
- CHISEL: the POLY fill, ~0.5-0.7 Mc, beside both.
- So the frame is **VU- and ZIGGY-bound about equally, ~1.6-1.8 Mc: ~45-60 fps** against 30.1 (the board's 60 fps
  threshold is 1.75-2.1 Mc). The next lever after that is the VU's per-polygon path (records, cache lookups), then the MAC.

## 7. Risks

- The cars (A, 0.92 of the 2.23 Mc) have not run on the VU yet: that half of the prediction is extrapolated.
- ACP is unverified: its writes must be visible to HP0 (ZIGGY) and HP2 (CHISEL) readers in order. Sharing HP2 with
  CHISEL is the safe default.
- One frame of latency needs a full-size POLY list (MAXP x 40 = ~245 KB, perhaps two): the 32X card's cart RAM is
  already tight. The list is carved at the path's first use; no room = the CPU path.
- The sort moved to the VU against the brief (section 3.1).
- Without posted stores on its port the VU loses ~80 % on collect (section 2): the posted buffer is not optional.

## 8. Proofs and tests

- `fpga/tests/test_vu_bench.py`: the VU netlist runs `vubench.zig` (OVAL, 8 fixed poses + 4 cockpit views at the cockpit's near plane, >= 30 polygons clipped) = the native host, word for word;
  ZM_RTL_BREAK=1: the program with mulsh as the Q15 op (`VU_BREAK=mulsh`) is caught.
- The cart's wasm is byte-identical with the VU code paths in the source (`fx.zig`'s mulsh is comptime-gated on the VU's
  root declaring `vu_zmx`).

## 9. Next

1. Whole frames: the job descriptor + knob block + layout hash; the snapshot test (a paused race frame's cart memory
   loaded at address 0 of the VU testbench, its kept list and keys compared with the cart's), cockpit and city frames.
2. The cars and smoke in the job; VU cycles of a whole DXBAY frame.
3. The SoC block (core + scratchpad + registers + ACP) behind `SocParams.vu1`, KESTREL byte-identical; OOC; then one
   PEREGRINE bitstream when the lead frees Vivado.
4. The machine model (the job served in the cart: the fallback is the model), the racer's key (an AZERTY-safe letter,
   chosen with the test-carts agent), the board run.
