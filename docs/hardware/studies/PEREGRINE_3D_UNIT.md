# PEREGRINE 3D unit: the scenarios (R85)

Status: **phase A measured** (29 Nov 2026): the racer's stages on PEREGRINE, Aura for Laura part by part, OOC
LUT/DSP/BRAM per scenario, the BRAM allocation, the VU ISA and the phase B recommendation are in
`PEREGRINE_3D_PHASE_A.md`; the costs below are the 24 Nov brainstorm's estimates, kept for the reasoning. The
scenario list itself is ROADMAP R85.

The model is the PS2: ZIGGY = the EE (game code), a "VU" = transform / clip / light / setup, CHISEL = the GS
(fill + texture). Matt's rules (23 Nov): no ARM / NEON in the render path (ASTROLABE stays a batch maths
coprocessor, "cheating" otherwise); every unit is optional behind the capability word (R41 B3), with the
software path as the fallback; KESTREL carts run unchanged on PEREGRINE; each unit needs a software model in the
machine wasm, since the gate runs carts in the browser / node.

## The five scenarios

| # | scenario | what | cost (est.) | sync / async | strength | weakness |
|---|---|---|---|---|---|---|
| S0 | software baseline | Q16 + ZM-X `mulsh` on ZIGGY (Kestrel Racing M1-M3) | 0 | sync | runs everywhere | every vertex costs ZIGGY |
| S1 | cheap ZIGGY additions (ZM-X) | dot3 / MAC Q16 on DSPs, 1/z estimate, min / max / clamp, packed SIMD 4x8 / 2x16 | hundreds of LUT | sync | small; wasm SIMD128 maps onto it | ZIGGY still does all the work |
| S2 | CHISEL as rasterizer ("the GS") | triangle / span setup; flat, Gouraud, affine / perspective texture spans | thousands of LUT | async (blitter queue) | fill rate is where texturing belongs | no help on transform |
| S3 | a VU core | BARD-like VexRiscv + ZM-X SIMD + DSP MACs + 16-32 KB BRAM scratchpad, descriptor queue (BARD-jobs plumbing), feeds S2 | ~3-6k LUT + BRAM | async (like VU1) | programmable: transform, clip, light, skinning, particles | a second CPU to program and sync |
| S4 | fixed-function T&L | hard-wired transform / clip / project / light, feeds S2 | ~2-4k LUT, 4-16 DSP | async | best throughput per LUT | rigid (PS1 GTE / GeForce 256, not the PS2 VU) |

Combinations: S1+S2 (cheap, broad) or S3+S2 (the real PS2 shape).

## S4 in detail: a pipeline, not a processor

No program counter, no instructions: stages that vertices stream through.

```
 cart (ZIGGY) writes a descriptor: matrix, light, vertex buffer, index list, output ring
        |
 [1 fetch]   DMA reads vertices from DDR (Q16 x,y,z + normal)
 [2 xform]   4x4 matrix x vertex: 12 MACs on DSP48s (3-4 DSPs time-shared, or 12 for 1 vertex a clock)
 [3 project] 1/z: reciprocal table + 1 Newton step, then x*f/z, y*f/z, viewport offset
 [4 clip]    outcodes; trivial accept / reject; the near-plane split (the only costly part)
 [5 cull]    2D cross product (backface), like the GTE's NCLIP
 [6 light]   N.L against 1-2 fixed lights -> a palette ramp index (flat shading)
 [7 key]     average z of the face -> sort bucket (the GTE's AVSZ3 / OTZ)
        |
 output ring: screen-space polygons + colour + depth key -> sort -> CHISEL fill (S2)
```

| | S3 (VU core) | S4 (fixed T&L) |
|---|---|---|
| what | a RISC-V with SIMD + scratchpad running a program | hard-wired stages, configured by registers / descriptors |
| speed | ~10-30 cycles a vertex (a program loop) | 1 vertex a clock pipelined (100 M vertices/s at 100 MHz): DDR fetch becomes the limit |
| cost (est.) | ~3-6k LUT + scratchpad BRAM | ~2-4k LUT + 4-16 DSP, little BRAM |
| flexibility | anything (skinning, particles, morphing, custom clip) | what was built in; a new effect = new RTL |
| software twin | runs the same RISC-V code: easy to keep equal | a C / Zig model of every stage, bit-exact vs the RTL |
| programming | microprograms (a second toolchain target) | fill a struct and kick it |

**The hard part of S4 is the near plane**: a clipped triangle makes new vertices, which breaks the one-in /
one-out stream. Hardware usually dodges it with a guard band (reject only polygons fully behind; the rasterizer
clips in screen space). CHISEL already clips to the screen, so a big guard band plus a near-plane "split or drop"
rule keeps S4 simple.

## S4-lite: GTE-style ZM-X instructions

The same stages as **synchronous ZIGGY instructions** instead of an async unit, like the PS1 GTE's `RTPT`
(transform 3 vertices), `NCLIP`, `AVSZ3`: the matrix lives in a few coprocessor registers, each instruction is a
handful of cycles. Maybe 1-2k LUT, reuses ZM-X's decode, maps easily in the wasm translator, and could even fit
KESTREL. Between S1 and S4: less speed than the async pipeline, but no queues and no sync model. A cheap stepping
stone to measure on the racer first.

## The trade-off and the lean (24 Nov)

- S4 is the console-designer choice: the most speed per LUT, but it bakes our renderer (flat-shaded, Q16, bucket
  sort) into silicon.
- S3 is the demoscener choice: the VU was loved because people did things Sony never planned.
- Lean for PEREGRINE: **S3**, with the GTE-style ZM-X instructions (S4-lite) as the cheap step measured first.
  Suggested order: S1 now (also helps KESTREL carts via SIMD), then S2 on PEREGRINE (texture spans in CHISEL),
  S3 only if the counters still show transform dominating after S1+S2.

## Fast and rigid vs 10-30x slower but programmable: the gap may not matter (24 Nov)

Per vertex S4 is ~10-30x faster than S3. At our polygon counts that gap mostly disappears (estimates): a frame is
~1.67 Mc at 100 MHz / 60 fps; take 3,000 vertices a frame (several times the racer oval):

| | cycles a vertex | 3,000 vertices | share of a frame |
|---|---|---|---|
| S0 (ZIGGY software) | ~150-250 | ~0.6 Mc | ~35 %, on the game CPU |
| S3 (VU core) | ~10-30 | ~30-90 k | ~2-5 %, in parallel |
| S4 (fixed T&L) | ~1 | ~3 k | ~0.2 %, in parallel |

- Both S3 and S4 take transform off the critical path. Once it is async and under ~5 % of a frame, the frame is
  set by **fill and sort** (S2's job), which neither touches. S4's extra speed pays only at tens of thousands of
  vertices a frame, and there CHISEL's fill rate and DDR bandwidth hit the wall first.
- **The gap shrinks if S3 is not a plain RISC-V**: a 4-lane Q16 MAC instruction on DSPs (matrix x vertex in 4
  instructions instead of 16 multiplies + adds: ~5-8 cycles a vertex), reciprocal and clamp as single instructions
  (shared with S1), two VU cores if LUTs allow. That is ~3-5x slower than S4, not 10-30x, and still programmable:
  essentially the real VU1 (a programmable core whose instructions are built around 4x4 matrix work).
- So the decision is not speed vs flexibility but **which bottleneck we buy for**. At "a few thousand polygons,
  flat or textured", S3 is fast enough and its flexibility (skinning, particles, morphing, demo effects) is free;
  S4 wins only at PS2-level polygon counts, where S2's fill rate is the real project.
- **Decide with data**: import the real Virtua Racing tracks (local only), read the racer's per-stage counters on
  KESTREL (vertex count, transform, collect, fill). Transform under ~20 % of the frame: S3, with S2 the priority.
  Transform dominating even with S1: S4 (or S4-lite) earns its rigidity.

## Local memory in the pipeline (Matt 28 Nov: "good usage of brams")

DDR latency on random access is the limit (ZIGGY ld.miss ~30 cycles, texels random), not bandwidth. Of the 7020's
~95 free RAMB36 (~380 KB, shared with the ZIGGY/BARD caches and FRESCO's line buffers), the 3D pipeline takes
about 80: two VU scratchpads 2 x 32 KB (vertices, matrices, UVs, lights; DMA bursts, double-buffered), CHISEL
texture memory 128 KB as EXPLICIT texture pages the cart uploads (PS1/GS style; a 16-32 KB texture cache only as
the fallback), and an on-chip z-buffer 320x200 x 16 bit = 128 KB (640x400 would need tiling: out of scope).
Sized after phase A measures the fill's split (texel fetch / pixel write / z) on the racer.

## The direction: an army of RISC-V cores, one band of the screen each (Matt 29 Nov: "I love that!")

PEREGRINE can't win on clock or on embedded memory (the PS2 had 4 MB of eDRAM at 48 GB/s). It wins on LUTs: ~37k free,
and a BARD-class core is ~1.7-2.4k LUT, so 8-12 small 100+ MHz RISC-V cores fit. The limits are BRAM (~95 tiles) and DDR
(four HP ports, shared). Band rendering turns that into a strength, Dreamcast-style (tiles on chip) but with parallel
cores instead of a custom chip:

- The frame (320x200) is split into N bands (8 x 25 lines). A band in RGB565 is 320 x 25 x 2 = 16 KB, its z the same:
  each BAND CORE keeps colour + z for its band in its own BRAM (~8 tiles) and draws every polygon touching it there
  (flat / Gouraud / textured / blended / z-tested) at BRAM speed, then writes the finished band to DDR ONCE.
- So DDR sees each pixel once a frame whatever the overdraw: the overdraw happens in BRAM. The 128 KB global z-buffer of
  the earlier BRAM plan goes away (each band core's 16 KB covers its band).
- Pipeline: the VU1 transforms / clips / sorts and BINS polygons per band -> N band cores rasterise in parallel ->
  FRESCO composites the frame (with improvement 7a's blend modes for glow layers). Each band core is a true-colour raster
  engine in software (blend, z, texture lookups from a texture page in its BRAM or a shared one), so improvement 7's
  blending and z come with little new RTL; CHISEL POLY stays for 8-bit work and as a setup engine.
- To size: cores per band vs BRAM (colour 16 KB + z 16 KB + code/texture), the binning cost on the VU1, DDR bandwidth for
  the band write-back (64 KB 8-bit / 128 KB TC a frame: small) and for textures, load balance (a busy band: steal work
  or finer bands). Yardsticks: Kestrel Racing and Aura for Laura (each part's README).

### Lessons from the Dreamcast's PowerVR2 (tile-based deferred rendering), for the band cores

From Rodrigo Copetti's Dreamcast write-up (copetti.org, "Graphics": Holly, the Tile Accelerator, the ISP and TSP), the
ideas that transfer to PEREGRINE's band cores (Matt, 29 Nov: "kind of funny to create a mix of the DC and PS2 pipelines":
PS2-style programmable VUs for geometry, a Dreamcast-style deferred raster in bands, FRESCO's ST/Amiga planes on top):

1. **Depth first, shade later.** The ISP resolved depth/stencil per tile before any shading; the TSP textured only the
   visible pixels. A band core does a z pass over its polygons in BRAM, then shades/textures only the winners: overdraw
   costs no texture fetch (Aura's hexagon tunnel overdraws 15-20 screens).
2. **Translucency sorted per band.** The hardware sorted translucent primitives itself ("order-independent"); a band is
   small, so sorting its translucent polygons in BRAM is cheap and carts need no global sort.
3. **Compressed textures (VQ).** A codebook + one index per 2x2 block, decoded in hardware at no cost: ~8:1, so a 64 KB
   texture page in BRAM holds what would take ~512 KB raw. The direct answer to the band cores' BRAM squeeze.
4. **Binning granularity.** The Tile Accelerator binned per 32x32 tile and dropped clipped geometry; align our bands
   with the VU's bin size (its per-record band mask costs ~3.5 % of the job, measured on the VU).

Budget caveat (VU agent, 29 Nov): VU 12 tiles + 8 band cores x ~8 (colour + z only) is the whole ~75 free, before each
core's own I$: band cores must be lean (tiny I$, no D$, LUTRAM tags) or fewer/taller bands; VQ textures matter.

## The yardstick

Kestrel Racing's per-stage counters (transform / sort / fill; R82). The oval no longer separates the scenarios:
it holds **60 fps with 8 cars on KESTREL** (board, 24 Nov). The yardsticks are the stress city (22 fps at R = 8:
collect 3.1 Mc + fill 1.6 Mc of the cart's 4.9 Mc) and the real Virtua Racing tracks once imported locally
(never committed). Fill being the second-biggest stage is why S2 likely pays first.

## Open questions for Matt

1. S3's shape: one VU, or two (a VU0-like sync macro mode + a VU1-like async unit, as on the PS2)?
   **Matt 28 Nov: two VUs** ("we have also our 2 VUs"): a VU0-like unit in sync with ZIGGY (macro mode) and a
   VU1-like async unit on a descriptor queue feeding S2. Queued after the f64 FPU (R85 improvement order).
2. S3's ISA: its own microcode, or RISC-V + ZM-X so the existing toolchain just works?
3. A study with OOC synth LUT numbers per scenario on the xc7z020 (Opus, after racer M4)?

## The dream target: Aura for Laura (Soopadoopa, PS2, Scene Event 2003)

Matt's favourite PS2 demo, source in `prototypes/aura_re/AuraSource` (local study copy). Read 24 Nov:

| part | where the work is | S3 (VU core) | S4 (fixed T&L) |
|---|---|---|---|
| tunnel raytracer (`tracer_vu.vsm`, 748 lines) | per-pixel ray tracing on VU1 at 320x128, GS bilinear upscale to 640x512 | yes (a program) | no |
| metaballs + cubemap (`meta_vu.vsm`, 1,596 lines) | 40 balls into a 45x16x16 field on the EE, surface + env map on VU1 | yes (scratchpad + f32 SIMD) | no |
| plasma, pixel particles, bonbon | per-point maths, lights, matrices on VU1 | yes | transform + light only |
| mesh test (`mesh_vu.vsm`) | textured mesh: transform, light, clip | yes | yes (its one job) |
| glow, radial / directional / gaussian blur (`glow.cpp`) | GS only: render to texture, alpha-blended bilinear copies, feedback | - | - (S2 / FRESCO) |
| music | Ogg Vorbis decoded on the EE | BARD (cf. MP3_BARD_STUDY) | |

What it changes:
1. **S4 is out** for this kind of demo: one part in six is T&L. The VU was used as a general SIMD computer.
2. **S3 must be f32 SIMD, not Q16**: the VU is 4-wide float and all of Aura's microcode is float. **Revised by
   phase A (29 Nov)**: read part by part, only the metaball tunnel's 1/z needs f32; a Q16 4-lane MAC is the base. A faithful VU-class
   core is ~4x the f32 FPU (2,348 LUT measured) plus DSPs: ~8-12k LUT [e]. Fits the 7020's ~36k free.
3. **The GS side is the bigger gap**: render to texture, bilinear filtering, alpha blending of full-screen textured
   quads several times a frame, a 640x512 true-colour frame (see TRUECOLOR_PLANE.md). CHISEL today: palette fills,
   copies, AFFINE. S2 needs blend + bilinear + true colour.
4. **Fill rate decides**: one 640x512 blur pass = 330k pixels, several a frame; the GS had eDRAM bandwidth, we have
   DDR. Measure that first. A reduced port (320x256, fewer blur passes) is plausible; 1:1 is probably beyond a 7020.

### Base camps (each one a cart or a measurement on its own)

| camp | what | hardware needed | proves |
|---|---|---|---|
| 0 | reference captures: the original in PCSX2 (local), frame timings per part (`timings.txt`) | none | the target, frame by frame |
| 1 | the tunnel tracer in software on KESTREL at 160x64 / 320x128 (Q16 or the FPU), upscaled | none | per-pixel cost; the raytrace carts are the precedent |
| 2 | a VU software model in the machine wasm (4 x f32 lanes, VU-like ops, a scratchpad, a job queue on BARD-jobs plumbing) + the tracer on it in the browser | none | the ISA and the cycle counts before any RTL |
| 3 | CHISEL blend + bilinear (+ the true-colour plane) on KESTREL or PEREGRINE: one glow / radial blur cart | RTL (S2) | the fill-rate question (point 4) |
| 4 | the VU core in RTL on PEREGRINE (BARD-like VexRiscv + f32x4), the tracer and plasma ported | RTL (S3) | S3's real LUT / speed |
| 5 | the remaining parts one by one: particles, mesh, metaballs + cubemap, then the whole demo | S3 + S2 | Aura for Laura on PEREGRINE |

Camps 0-2 need no hardware and no PEREGRINE board; camp 1 alone already shows how far KESTREL gets.
