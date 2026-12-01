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
tightly coupled data port at 0x9E000000 (ZmTcm.scala; no scratchpad behind it after section 6). The core chosen in
section 6 is this one.

| OOC xc7z020, 9 ns (111.1 MHz), placed and routed | LUT | FF | BRAM tiles | DSP | WNS |
|---|---|---|---|---|---|
| ZmVu_VexRiscv (core alone, its caches) | 2,410 | 1,474 | 12 | 4 | +0.087 ns |
| the I$ 16 / D$ 8 KB variant (section 6) | 2,412 | 1,452 | 12 | 4 | +0.029 ns |

The core alone, its TCM and bus ports unconstrained: **the block is not timed yet**; +0.03 to +0.09 ns, run to run, is
under the project's +0.2 ns margin. Inside the SoC the fallbacks are `relaxpc` or the static predictor.

## 5. Whole frames (milestone 2, 29 Nov): the job, bit-exact on the VU core

- **The job** (`apps/zig/scenes/racer/vujob.zig`, extern, ~5 KB): the frame and track addresses, R, decals, the far
  ring, the view (bytes), the cars' snapshots + ground faces, the smoke's snapshot (the game ticks on while the VU
  works), the caches, the list / breaks / their capacities, and the **globals block**: every module global the
  geometry reads (`clip.near` and the clip breaks, `project.shade/headroom`, `hide.mask`, `carlod.*`, the cull and pick
  break knobs, `haze.active/lut/band_of`, `smoke.hidden`, `carmodel.active`, `carview.posed_vs/fs`), copied byte for
  byte by one comptime tuple both builds share. `layoutHash()` covers Job, Frame, Track, Face, Entry, Cache, Rec,
  Stats, View, Snap, carmodel.Set, Smoke and the record: a job of another layout is refused (err 2) and the cart takes
  the CPU path; it caught a stale cart in practice.
- **The cart side** (`vupath.zig`, key **F8**: F1-F10 pass through glass and are AZERTY-safe; POLY's is Shift+P): frame
  N builds job N, draws job N-1's sky and list (POLY over each range between breaks, a shadow / smoke record through the
  AffineSink's emitter; no POLY: the CPU emitter), then serves job N itself where no VU is. One job slot, a `Drawn`
  copy of the last answer, one list (carved once: on the public cart 251,840 bytes were free, so the list holds 5,703
  of MAXP's 6,144 records; a frame past it reports err 3 and the path turns itself off).
- **Pixels**: `apps/harness/racer_vu.mjs` (in the racer gate): the oval and the city at the 8 poses, VU path = CPU path
  byte for byte = racer_headless.mjs's pins; a paused race frame with the pack (shadows and smoke as breaks) = the CPU
  path with its records through POLY and, capabilities off (KESTREL's path), through the CPU emitter; the oval's poses
  without POLY too; `--break breaks` (shadows / smoke skipped) is caught.
- **The VU core on real frames** (`fpga/tests/test_vu_frame.py`: `tests/vu/snap.mjs` dumps the cart's memory between a
  job's post and its serve, the VU program `apps/zig/racer_vu_job.zig` runs the job on the VU netlist in Verilator with
  that memory at address 0): the answer, the POLY list and the break list = the cart's serve byte for byte on four
  frames: an oval race on the AI pilot (317 records, 40 breaks), the cockpit (221 / 35, near-plane clips), the grid
  (220 / 40, the pack bunched), the city flyby at R 8 (766 / 0). ZM_RTL_BREAK=1: the mulsh mutant is caught.
- **Cycles, warm** (the second run of the job: tilecull's spheres are built once a track) on the chosen core (I$ / D$
  16 KB, the stack in cached DDR, section 6), posted stores (held 2 cycles), read wait 32:

| frame | geometry (vis + collect + far + smoke + cars + sort) | list | total |
|---|---|---|---|
| oval race, 8 cars | 0.561 M | 0.057 M | 0.618 M |
| cockpit | 0.510 M | 0.040 M | 0.550 M |
| grid | 0.412 M | 0.039 M | 0.452 M |
| city flyby R 8 | 1.418 M | 0.135 M | 1.553 M |
| **32X DXBAY race, 8 FORMULA cars** (LOCAL disk, never committed) | **1.035 M** | **0.123 M** | **1.157 M** |

- **The bus it will share** (HP2 beside CHISEL's fill), DXBAY: read wait 64 instead of 32: +10 % (1.276 M); stores held
  6: +19 % (1.378 M); both: +25 % (1.446 M); stores held 18 (blocking): +107 % (2.40 M).
- **The globals block is tested off its defaults**: a GLACIER race at R 5 with the haze on (`racer,haze,on`), scenery
  hidden, the three far-car knobs, decals off, the LIT shading and the shadow headroom: bit-exact (78 records, 9
  breaks), and a VU program that ignores the block (`VU_BREAK=globals`) is caught.
  DXBAY's job is bit-exact too (690 records, 23 breaks; the 32X disk leaves room for a 3,030-record list).
- **Against ZIGGY** (frame_cost's model of the cart on race frames close to these, not identical: the race's clock
  differs by the F8 frames): oval 0.96 Mc for 320 kept polygons (mulsh as one op), DXBAY 1.51 Mc for 546, the earlier
  paused DXBAY POL frame 2.26 Mc for 672 (= the board's C + A, 2.23): **ZIGGY ~2,800-3,400 cycles a kept polygon, the VU
  ~1,750-2,050: ~1.5-1.9x**. The oval's frame is mostly cars, whose code is heavy (prep, floor keys, wheel posing), so
  the gain is smallest there; the 32X tracks' scenery is where the VU gains most.

## 6. Caches and BRAM (lead, 29 Nov: fit ~11 tiles, try I$ 8 + D$ 4 KB + a 16 KB scratchpad)

The bench's collect alone (CITY, 11 poses) barely cares: I$ 8 / D$ 4 KB costs +3.2 %. Whole frames do (the cars' code):

| I$ / D$ (KB) | race | grid | cockpit | city | worst |
|---|---|---|---|---|---|
| 16 / 16 | 0.628 M | 0.455 M | 0.557 M | 1.574 M | (base) |
| **16 / 8** | +3.1 % | +2.1 % | +3.9 % | +1.8 % | **+3.9 %** |
| 16 / 4 | +7.1 % | +5.5 % | +7.9 % | +5.9 % | +7.9 % |
| 8 / 8 | +10.5 % | +15.1 % | +12.9 % | +2.2 % | +15.1 % |
| 8 / 4 | +15.1 % | +17.9 % | +17.5 % | +6.1 % | +17.9 % |
| 8 / 2 | +21.2 % | +24.4 % | +24.6 % | +15.8 % | +24.6 % |

**BRAM per configuration** (Vivado OOC on the xc7z020; the cycle table was the first half of the answer):

| I$ / D$ (KB) | tiles (RAMB36 + RAMB18 / 2) | worst cycles vs 16 / 16 |
|---|---|---|
| 16 / 16, 16 / 8, 16 / 4 | **12** (5 + 14 / 2) | 0 / +3.9 / +7.9 % |
| 8 / 8, 8 / 4 | **10** (3 + 14 / 2) | +15.1 / +17.9 % |

A smaller D$ saves **no** BRAM: its data is four byte lanes a way, each lane one RAMB18 at any depth up to 2,048 (16 KB
2-way), so 8 RAMB18 for 2 KB as for 16 KB; the 14 RAMB18 are those 8 + the tags + the branch history. Only the I$ moves
tiles, and an 8 KB I$ costs 10-15 % on the cars' code. **Chosen: I$ 16 KB, D$ 16 KB (VuD16Dyn8SxZmxT, `make
vexgen-vu`): 12 tiles**, one over the lead's ~11; I$ 8 KB is the fallback (10 tiles, +10-15 %).

**The small memories** (review: the netlist forces `ram_style = "block"` on the tags, the branch history and the register
file). Moved to LUTRAM, OOC routed at 9 ns, I$ / D$ 16 KB:

| in LUTRAM | tiles | LUT | WNS |
|---|---|---|---|
| none (the chosen netlist) | 12 | 2,410 | +0.087 ns |
| the branch history + the register file | **10** | 2,799 (+389) | -0.045 ns |
| + the four tag RAMs | **8** | 3,356 (+946) | -0.109 ns |

So the VU can be 10 tiles for ~400 LUT if the SoC run closes it (-0.045 is within run-to-run noise here), 8 for ~950
LUT and a stage of timing work. The same trade applies to every BARD-class band core. **Matt, 29 Nov: the VU stays at
12 tiles as built; the LUTRAM patch (history + register file, -2 tiles) is an option, decided later together with the
band cores** (a vexgen patch: each memory's ram_style).

**No scratchpad.** The data cannot live in one: the track, the vertex cache and the records are cart memory hundreds of
KB wide. Its only use was the stack (high-water mark 4,060 bytes on every frame), and the stack in cached DDR measured
**2 % faster** than on the tightly coupled port (race 0.561 vs 0.574 M, city 1.418 vs 1.448 M): the VU has none, which
saves its 2-4 tiles. The core keeps the TCM port (vexgen `tcm`), tied off in the SoC, for a later kernel that streams
through one (the band cores' binning, Aura's VU parts).

## 7. The SoC plan (decided 29 Nov, not built yet)

- **Bus: HP2, shared with CHISEL** (the lead), behind a posted-store buffer (soc/zm_hp_posted.py, 8 deep: blocking stores
  cost +80 %, section 2). The port does not order the VU's list writes before CHISEL's reads (reads and writes are
  shared separately): the DONE fence does (below). ACP is a later option
  once its write visibility to HP0 and HP2 readers is verified.
- **The program ships on the cart's disk** (Matt, 29 Nov: per cart, like a PS2 game's own VU microcode; not on the
  card like BARD's snd.bin). The cart reads it from its disk into its own memory at start (4 KiB aligned) and the
  firmware points the VU at it (PROG, PSIZE); the capability bit says a VU exists, the layout + source hash in every
  job refuses a program from another tree (err 2: the cart serves its jobs itself).
- **Map** (the VU's D-bus, soc/zm_vu.py VuMap): [0, LIN) = the cart's linear memory at the cart's own offsets (VBASE
  less HW_VIDEO_BASE is its bus base), so the racer's pointers inside Frame / Track / the car model are valid unchanged;
  [0x40000000, + PSIZE) = its program window, the cart's memory at PROG (image + bss + stack); no scratchpad (section 6);
  0x9F000000 = its registers
  (soc/zm_vu_regs.py: CTRL, PROG, PSIZE, LIN, JOB = the kick, HEAD, DONE, FREE, CYCLES, FAULT, ID). Anything outside
  the two windows faults: answered, nothing written, FAULT latches the address and the VU is held in reset. The fence is
  the cart's linear memory, never the 32 MiB window (BARD's image sits at +14 MiB).
- **Coherence**: the VU's D$ is write-through; it drops it when a job starts; its stores are posted, so `done` is written
  after a fence. ZIGGY drops its D$ when it sees `done` (as BARD jobs do). The VU's list phase waits for ZIGGY's
  list-free (written after the last fill's sync); the cart's fallback serves at that same point.
- **BRAM**: see section 8.

### The block, built (soc/zm_vu.py, zm_vu_regs.py; `--vu1`, SocParams.vu1, preset PEREGRINE_SYS111_VU)

- KESTREL's release SoC is unchanged: its generated .xdc, Vivado script and build script are byte for byte the same with
  and without this code, its .v differs only by the date and LiteX's hierarchy-comment order. PEREGRINE with `--blit
  --chisel-poly --vu1` elaborates; CHISEL then reaches HP2 through `AXIShare([CHISEL, VU], HP2)` (soc/zm_axi_share.py).
- **The HP2 share** (soc/zm_axi_share.py): LiteX's `AXIArbiter` hands a channel over only when its master has nothing
  outstanding; CHISEL keeps single-beat reads in flight back to back, so the VU starved for a whole fill
  (tests/test_axi_share.py measures it: past 1,500 cycles an access). AXIShare shares the port a transaction at a time,
  round robin, both masters in flight (R beats and B responses routed by order FIFOs, every request on the port's one
  AXI ID so the slave answers in order): beside a CHISEL-like stream the VU's accesses complete in < 400 cycles with the
  right data and the stream keeps at least a beat in 8 each way; a mutant routing R by the last issuer is caught.
- Proofs: tests/test_vu_soc.py (Migen: the map, the fault, a program window past LIN refused, a refill burst through
  the registered map stays ONE AXI burst, the kick, DONE after the stores; two mutants caught);
  **tests/test_vu_block.py: the whole block in Verilator** (tests/vu/block_top.py: the real core, map, fence, registers,
  posted bridge, AXIShare and the DDR model; tests/tb/vu_block_tb.cpp as ZIGGY on VU_WINDOW): the cart's snapshot at 0,
  the server program at PROG, two kicks of the race and the city jobs: their answers, POLY lists and break lists = the
  cart's serve byte for byte (race: 1.17 M cold, 0.62 M warm); the mulsh mutant caught; test_vu_frame.py's server-loop case (the program the cart's disk ships, `apps/zig/racer_vu_serve.zig`: kicked through
  VU_REGS, it answers the race frame as the cart did; its footprint in cart RAM is ~108 KB, stack after .bss).
- **VuMap is registered**: combinational, its compares and add were 21 logic levels between the core's bus and the
  bridge (-1.915 ns at 9 ns, routed OOC). Registered, a beat costs one more clock: the DXBAY job +7 % (1.158 -> 1.243 M,
  vu_tb ZM_TB_BEAT=1).
- **OOC timing at 9 ns** (`tools/vu_ooc.py`: the VU block + the HP2 arbiter, xc7z020, placed and routed):

| core | LUT | FF | BRAM | DSP | WNS | DXBAY job (beat + 1) | worst path |
|---|---|---|---|---|---|---|---|
| VuD16Dyn8SxZmxT (chosen), map combinational | 2,952 | 2,159 | 12 | 4 | -1.915 | 1.158 M | the map into the bridge |
| VuD16Dyn8SxZmxT, map registered | 2,966 | 2,294 | 12 | 4 | -0.056 | 1.243 M | in the core: PC -> regfile address |
| the same, with the release's fit_timing directives (TIMING_DIRECTIVES=1), LiteX's AXIArbiter | 2,923 | 2,311 | 12 | 4 | +0.216 | 1.243 M | met (one run) |
| **chosen: registered map + AXIShare + the PROG bound, release directives** | **2,990** | **2,264** | **12** | **4** | **+0.085** | **1.243 M** | met (one run), under the +0.2 margin: the core's execute -> mtvec / fetch PC |
| the same, default directives | 2,997 | 2,272 | 12 | 4 | -0.527 | | the core's execute -> fetch PC |
| the same, static predictor, release directives | 3,011 | 2,177 | 11 | 4 | +0.013 | 1.323 M | no better: noise |
| + relaxpc | 2,942 | 2,315 | 12 | 4 | -0.219 | 1.257 M | in the core: RS2 compare -> regfile |
| + regfile and history in LUTRAM | 3,330 | 2,398 | 10 | 4 | -0.252 | 1.243 M | in the core |
| static predictor (VuD16SxZmxT) | | | | | -0.013 | 1.323 M (+6.5 %) | in the core: execute -> fetch PC |

  With Vivado's default directives what is left is VexRiscv's own execute-to-fetch paths; with the directives the board's
  release builds with (place ExtraTimingOpt, phys_opt and route AggressiveExplore: soc/zm_z7.py fit_timing) the block
  meets 111.1 MHz in both runs (+0.216 ns, then +0.085 with AXIShare), the chosen core and the dynamic predictor kept;
  the OOC top leaves CHISEL's side of AXIShare as bare ports, so its muxes are timed only from the VU's side. Run to run the OOC moves by ~0.1-0.2
  ns, and inside the full SoC (~90 % LUT with every improvement) it can close lower: the static predictor is the
  fallback (+6.5 % cycles).

### The cart and firmware side (system table 1.31, capability bit 9 `vu1`)

- **ABI**: `env.hostVuJob(op, arg)` (tools/host_bridges.py VU; `zg.vu`, libs/zig/vu_job.zig): OPEN the program (a ZVU
  header in the cart's memory, its image after it), KICK a job, DONE(k) (1: answered, ZIGGY's D$ dropped; 0: not yet;
  2: a fault), FREE(k) the k-th list drawn, CLOSE. Every software host answers 0 (the loader, the native host, the
  harnesses' stubs); `caps.EMULATED` leaves vu1 out of the machine's default word, so no software host claims a VU.
- **Firmware** (fpga/cycles/bvu.c, bvu.h; `ZM_VU=1` images only, cycles/board.mk): OPEN checks the header and that the
  window [PROG, PROG + footprint) lies inside the cart's memory (bvu_window_ok, tests/test_bvu.py with a mutant) and
  that the VU answers its ID, then PROG / PSIZE / LIN / RUN; KICK refuses a job outside the memory and a kick while a
  job is unanswered (the single-slot rule); DONE checks FAULT, then DONE >= k and flushes ZIGGY's D$. bcaps_word.h
  declares vu1 only in a ZM_VU image (tests/test_bcaps.py: a peregrine_vu flavour and a mutant claiming it everywhere).
- **The program on the disk**: `tools/racer/vu_program.sh` builds apps/zig/racer_vu_serve.zig with Zig alone (its
  compiler_rt, start.S, link.ld) into `apps/zig/assets/screens/racer/racervu.zvu` (59 KB; footprint 92 KB), committed
  and checked in the racer gate (`--check`); tools/mkdisks.sh puts it on the racer disk as RACERVU.ZVU.
  tests/test_vu_block.py runs that very file on the whole block: the race frame answered as the cart did.
- **The cart** (vuremote.zig): with vu1 and the file on its disk, carve() also reads the program into a 4 KiB aligned
  buffer and opens it; each frame waits for the last job (one in flight), rebuilds and kicks it, draws the last answer and
  FREEs its list; a fault or ~2 M polls without an answer close the VU and the cart serves from then on. A job served on
  the cart (vujob.serveHere) puts the live globals back after it, so a key pressed since the post is never undone.
  racer_vu.mjs plays the VU with the cart's own server (racerVuServeAt): the program opened once, one job in flight,
  every list freed, the same pixels at the poses and in the paused race. Public cart: the list drops to 3,243 records
  with the program's 92 KB carved.

## 8. Next stage: R103's band cores (Matt 29 Nov)

The pipeline after the VU is an army of 8-12 BARD-class band cores, each owning a 320 x 25 band (colour + z, 16 + 16 KB
RGB565 in its own BRAM), drawing every polygon that touches its band on chip and writing the band to DDR once. The VU
feeds them: transform / clip / sort, then bin per band.

- **Output stage ready for it**: POLY records stay the first target (they run today). The job can also write a **band
  mask per record** (`Job.bands`: a u16 per record, bit b = the polygon covers a row of band b by the emitter's own
  first-row rule; `Job.band_rows`, 25 = 8 bands, up to 16; `scenes/racer/vubands.zig`, the divide is a multiply,
  checked for every band height). A band core walks the sorted list and keeps its bit: the painter's order is kept for
  free. A per-band index list is the alternative (each core reads only its records, ~1.3 indices a record written).
- **Binning cost on the VU** (measured, warm): race +23 k cycles (317 records), cockpit +15 k, grid +16 k, city +54 k
  (766): **~70 cycles a record, ~3.5 % of the job**.
- **BRAM: tight** (Matt, 29 Nov). Phase A counted ~75 RAMB36 free once improvements 3-5 land; the old plan's 32-tile
  global z-buffer leaves that budget unallocated. VU1 12 tiles + 8 band cores x ~8 (colour + z only) = **~76: the whole
  budget, before each band core's own I$ and D$** (a BARD-class core with this VU's caches is itself 12 tiles), and
  nothing left for CHISEL's 18.5-tile texture page. Lean band-core options, inputs for R103's design:

  | option | saves a core (tiles) | cost |
  |---|---|---|
  | a tiny I$ (4 KB, one tile) or a program in its band BRAM's spare | ~3-4 | a fill loop must fit: no cars' code on a band core |
  | no D$: its data is the band (colour + z) and the record list it streams; uncached loads of the list | ~4 (8 RAMB18 + tags) | each record read at DDR latency unless prefetched (a small FIFO of records, LUTRAM) |
  | the tags, branch history and register file in LUTRAM (measured on the VU: -2 / -4 tiles) | ~2-4 | ~+400 / +950 LUT a core, the timing |
  | the dynamic predictor off (its 256 x 56 history) | ~0.5-1 | a few % on branchy fill loops |
  | fewer, taller bands (6 x 34 rows, 4 x 50) | 2-4 cores' worth | a band's colour + z memory grows with its rows |
  | 16-bit colour + 8-bit z (24 bits a pixel instead of 32) | ~2 per core | z precision (the racer has none; Aura's parts sort) |
  | colour only, z in the VU's sort (painter's order, as the racer) | ~4 per core | no per-pixel z |

  With a 4 KB I$, no D$ and LUTRAM tags a band core is its band memory (~8) + ~1: 8 cores ~72 + the VU 12 = ~84 tiles,
  still over ~75 by the texture page's margin: 6 taller bands or 24-bit pixels are the likely fit.

## 9. Prediction (DXBAY POL race at 111.1 MHz) [e]

- ZIGGY with the VU: the OSD frame minus C + A: 2.99 - 2.23 = 0.76 Mc, plus ~0.1 Mc to post the job and fire the list,
  plus what runs outside the OSD (~0.7 Mc): **~1.5-1.6 Mc paused**; a racing frame adds the tick (T ~0.32 Mc, phase A):
  **~1.8-1.9 Mc racing**.
- The VU: **1.24 M** on a DXBAY race frame of 690 polygons with the registered map (section 7; 1.16 M without), about
  1.35-1.55 M with HP2 busy (section 5's sensitivity), beside ZIGGY.
- CHISEL: the POLY fill, ~0.5-0.7 Mc, beside both.
- So a race frame becomes **ZIGGY-bound at ~1.8-1.9 Mc: ~58-60 fps**, at the edge of the 60 fps band (~1.9-2.3 Mc at
  111.1 MHz), against 30.1 today, with one frame of latency. The VU keeps ~0.4-0.6 Mc of headroom; ZIGGY's tick + HUD is
  the next limit (the tick could be the next job).

## 10. Risks

- **Rules for the SoC step** (review, 29 Nov): with a real VU a job is in flight across the next update, so it is
  drained before anything touches `d.f`, the caches, the stage scratch, the track or car buffers (the course and garage
  selects draw with `d.f`; a track or car load; F8 off), and `drawn` is cleared at those points (today re-enabling F8
  shows one stale frame); the VU never sees `tilecull.forget()`, so the job carries a track generation; the bus fence
  is the cart's linear memory, not the 32 MiB window (BARD's image sits at +14 MiB); the layout hash does not catch
  code drift between the cart and the VU image: the job also carries a source stamp; how the VU's rv32 image reaches
  the board (the card, like BARD's snd.bin, or the cart's disk) is the lead's call.

- The cars now run on the VU (section 5), but on public frames only: the 32X DXBAY frame's VU cycles are not measured
  (the 32X data is local; its snapshot is a local run, never committed).
- HP2 is shared with CHISEL: the VU's job traffic and CHISEL's fills now compete for one port (not measured).
- Cart RAM: the public cart had 251,840 bytes free, so the list holds 5,703 records; the 32X card has less, and a
  frame past the list's capacity turns the path off (err 3). The list must shrink (a band core reads it once) or
  share the library's stage.
- The sort moved to the VU against the brief (section 3.1).
- Without posted stores on its port the VU loses ~80 % on collect (section 2): the posted buffer is not optional.

## 11. Proofs and tests

- `fpga/tests/test_vu_bench.py`: the VU netlist runs `vubench.zig` (OVAL, 8 fixed poses + 4 cockpit views at the cockpit's near plane, >= 30 polygons clipped) = the native host, word for word;
  ZM_RTL_BREAK=1: the program with mulsh as the Q15 op (`VU_BREAK=mulsh`) is caught.
- `fpga/tests/test_vu_frame.py` (section 5), `apps/harness/racer_vu.mjs` (section 5, in the racer gate),
  `apps/zig/scenes/racer/vujob_test.zig` + `vubands.zig`'s tests (native).
- Milestone 1: the cart's wasm is byte-identical with the VU code paths in the source (`fx.zig`'s mulsh is comptime-gated on the VU's
  root declaring `vu_zmx`).

## 11b. The bitstream (29 Nov)

`PEREGRINE_ALL_F64_TC7A_VU_SYS111` (soc/board_soc.py) = the combined set D + `vu1`, Vivado 2026.1 `perf`, 111.1 MHz:

| run | sys WNS / WHS | comp | LUT | BRAM tiles | DSP |
|---|---|---|---|---|---|
| s1 `perf` (kept) | +0.092 / +0.017 | +0.566 | 26,814 | 71 | 89 |
| s2 `explore` | +0.073 / +0.053 | | | | |
| set D (no VU) | +0.255 / +0.024 | +0.326 | 23,809 | 59 | 85 |

The VU costs what the OOC block said (+3,005 LUT, +12 tiles, +4 DSP). Every constraint is met but sys sits under the
+0.2 ns margin; the worst paths are the VU core's own execute -> fetch (decode RS2 -> fetchPc), as in the OOC run, so the
lever is in the core (relaxed PC, or the VU on its own slower clock), not the bus glue. Card: prototypes/peregrine_day1/
combined/E (table 1.31, ZM_VU=1). The 32X disk leaves too little cart RAM for the list beside the track library, so
there the program and list live in the library's stage past the frame scratch, placed again after every drain
(vupath.zig stage()).

### 11c. On the board (30 Nov, Matt, set E, RACER VU 32X on DXBAY)

| path | OSD fps | cart_c (Mc) | frame_c (Mc) |
|---|---|---|---|
| CPU (POL), SHOT0132 | 33.8-34.3 | 2.90 | 3.22 |
| VU1 (F8) | ~57 average, 51 where polygons are densest, 60 peaks (55.1 at the glass stats read) | 1.69 | 2.00 |

The first real VU run: +60 % fps, the prediction (58-60) not quite reached: the frame still sits at ~2.0 Mc, inside the
1.75-2.1 Mc band. The `racer,vu,*` console lines do not reach the board's syslog or UART (glass's stdout is a pipe),
so the proof is the OSD fps and `glass ctl stats`.

## 12. Next

1. (done) The SoC block, its OOC timing, the ABI and firmware (sections 7 and above).
2. A PEREGRINE `--vu1` bitstream on the combined set (the lead: Vivado is queued behind it), a card with a ZM_VU=1
   system image, then the board: F8 on DXBAY, the OSD's fps.
3. The list's RAM on the 32X card (3,030 records before the program's 92 KB): share the library's stage or shrink the
   records.
4. The band mask on by default once the band cores exist; the per-band index list measured against it.
