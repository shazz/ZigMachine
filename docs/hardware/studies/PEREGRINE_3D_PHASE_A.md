# PEREGRINE 3D unit, phase A: measured (R85 improvement 6)

Measured 29 Nov 2026 (night), branch `feat/peregrine-3d` from b59cc2ff. The study is `PEREGRINE_3D_UNIT.md`; this
file is its phase A decision note: what the racer and Aura for Laura ask of a 3D pipeline, what each scenario costs
on the xc7z020, and what phase B builds first. [e] marks an estimate; everything else was measured.

## 1. Kestrel Racing on PEREGRINE (board, 111.1 MHz, FRESCO bit d89a1af3, system e12da220)

Cards as installed (RACER OPT / RACER OPT 32X, e7d93c58), driven with `glass ctl` (load, keys, `stats 5`, `shot`):
race = AI pilot (`L`), 9 s after the start, OSD on. OSD stages in Mc (the OSD's 100 us = 10,000 cycles on both
boards: R97). `cart` = glass `cart_c`.

| scene (R) | T tick | C collect | A cars | F fill | H HUD | total OSD | cart_c | fps |
|---|---|---|---|---|---|---|---|---|
| city flyby (8) | 0 | 1.86 | 0 | 1.35 | 0.03 | 3.36 | 3.50 | 32.6 |
| city flyby (4) | 0 | 0.37 | 0 | 0.44 | 0.02 | 0.94 | 0.99 | 50.0 (waits outside the cart) |
| oval flyby (8 / 4) | 0 | 0.23 / 0.15 | 0 | 0.12 / 0.10 | 0.02 | 0.48 / 0.38 | 0.58 / 0.46 | 60 |
| OVAL race (8) | 0.15 | 0.19 | 0.43 | 0.28 | 0.14 | 1.31 | 1.52 | 60.3 |
| NEON race (8) | 0.21 | 0.21 | 0.60 | 0.43 | 0.15 | 1.73 | 2.06 | 50.3 |
| GLACIER race (8) | 0.23 | 0.17 | 0.74 | 0.49 | 0.15 | 1.91 | 2.43 | 48.5 |
| 32X DXFOREST race (8) | 0.38 | 0.82 | 0.87 | 0.75 | 0.15 | 3.09 | 3.90 | 28.7 |
| 32X DXBAY race (8 / 4) | 0.32 / 0.33 | 0.77 / 0.68 | 0.84 / 0.89 | 0.81 / 0.80 | 0.14 | 3.00 / 2.96 | 3.45 / 3.53 | 29.1 / 30.2 |
| 32X DXACRO race (8) | 0.31 | 0.97 | 0.76 | 0.71 | 0.15 | 3.02 | 3.36 | 30.3 |
| 32X DXHIGH race (8) | 0.25 | 1.03 | 0.53 | 0.67 | 0.15 | 2.75 | 3.34 | 27.5 |
| 32X DXSAND race (8 / 4) | 0.31 / 0.28 | 0.55 / 0.42 | 0.84 / 0.81 | 0.67 / 0.64 | 0.15 | 2.62 / 2.41 | 2.98 / 2.66 | 35.4 / 36.8 |

S (sort) is 0.01-0.03 and K (sky) 0.05-0.07 everywhere. The 32X flyby on DXBAY read C 1.09 F 0.49 (R 8, near POV).

- **PEREGRINE = KESTREL in cycles.** Every race's `cart_c` is within ~2 % of KESTREL's of 28 Nov (DXBAY 3.45 vs 3.42 Mc,
  DXFOREST 3.90 vs 3.93, public OVAL 1.52 vs 1.57): the 111.1 MHz clock is the whole gain (DXBAY 25.4 -> 29.1 fps).
- **In a race the draw distance barely matters**: R 8 -> 4 moves DXBAY's C by 0.09 Mc and nothing else; the cars (A)
  and the fill are the frame. R matters only in a flyby of a dense track (the city: C 1.86 -> 0.37).
- **Where a race frame goes** (32X, the five courses): geometry C + A = 50-60 %, fill F 24-27 %, the tick 9-12 %, HUD 5 %.

### The transform inside C and A: measured on the board

The OSD has no transform stage: C is cull + vertex fetch + transform + clip + project + key, and A is the cars' prep
+ the same path for their faces. A probe build of the public cart (`prototypes/peregrine_3d/racer_phaseA_probe.patch`,
local; its program added to the card's `KESTREL/progs/by-hash/266e690b...rv32`, the cart itself bind-mounted from
the board's /tmp over the installed one, then unmounted) has key `'`: every cache-missing vertex's arithmetic
(rotate, outcodes, guard, `rcp`, project) runs a second time into a discarded sink, so the growth of C + A is the
transform's own cost (plus one call a vertex, ~10 cycles). Frames paused (`p`: the same view drawn every frame,
the OSD repeats to the unit), three off/on pairs each, OSD in Mc:

| paused frame (R 8) | off: C / A / F / total | on: C / A / total | transform | share of the frame |
|---|---|---|---|---|
| city flyby | 2.21 / 0 / 1.47 / 3.83 | 3.08 / 0 / 4.70 | 0.87 | 23 % |
| GLACIER race | 0.24 / 0.64 / 0.41 / 1.56 | 0.31 / 0.83 / 1.81 | 0.26 | 17 % |
| NEON race | 0.27 / 0.60 / 0.46 / 1.59 | 0.36 / 0.79 / 1.86 | 0.28 | 18 % |

A paused race has no tick (T 0); with its ~0.2 Mc the race share is ~15-16 %. **The transform is 15-23 % of the
frame**: under the study's ~20 % line in a race, just over it in the stress city. The rest of collect (cull, the
vertex and cache-entry DDR reads, clip, key, push) is 1.34 Mc of the city's C. The 32X courses were not probed
(their cart is the music build, another program); the public tracks share the code path.

### The fill's split: measured

The racer fills flat polygons in the painter's order: **no texel reads and no z**, so the brief's texel / pixel / z
split cannot exist on it. Its F stage is the CPU edge walk (3 stores a span into AFFINE records), the shadows'
CPU darkening, and the waits for CHISEL. Probes 4 (the AFFINE op's issue, which waits for the previous op) and 5
(the shadow syncs and the fill's last op) on the same paused frames:

| paused frame | F | CHISEL waits (4 + 5) | CPU (edge walk + shadow darken) |
|---|---|---|---|
| city flyby | 1.47 | 0.08 (5 %) | 1.39 (95 %) |
| GLACIER race | 0.41 | 0.055 (13 %) | 0.36 (87 %) |
| NEON race | 0.46 | 0.076 (17 %) | 0.38 (83 %) |

CHISEL is not the limit; the CPU's setup is: **F is S2's to take**, and in every frame it is larger than the transform
(city 1.39 vs 0.87, GLACIER 0.36 vs 0.26, NEON 0.38 vs 0.28 Mc).
## 2. Aura for Laura, part by part (from the source; LOCAL ONLY: numbers here, no code)

From `prototypes/aura_re/AuraSource` (no licence for the demo's own code: study only). PAL, 50 fps, each frame a
640x256 field of 32-bit colour (640x512 interlaced); VU1 at 294.9 MHz = 5.9 M cycles a field. The author hit that
budget (the NTSC build cuts subdivisions, balls, particles). Pixels are for a 640x256 field (x0.39 at 320x200).

| part | VU1 program | geometry a frame | VU cycles a frame | pixels written | texel reads | blend / filter / z | texture set |
|---|---|---|---|---|---|---|---|
| BonBon (x2) | bonbon_vu | 62,640 v / 58,320 tri | 3.5 M | 2.83 M (15-pass glow) | 9.3-11.3 M | additive glow x13, bilinear, z | 64 K + 2 x 640 K targets (8-bit OK) |
| 3D pixel / voxels | mesh_vu + pixel_vu | 2.3k tri + <= 12k [e] | 0.1 + <= 0.35 M [e] | 0.6-0.7 M | ~1 M | copy, z, CPU readback | 64 K + 2 x 128 K target |
| tunnel tracer | tracer_vu | 40,960 points | 4.1 M [e] (3.4-13.7) | 0.62 M | ~1.0 M | alpha, fog, bilinear | 64 K + 160 K target |
| hexagon tunnel | plasma_vu | 120k tri (216k split) | 1.78 M (3.2 M) | 2.5-3.3 M [e] | 0.82 M point | lerp-by-constant x5, z | 640 K target |
| metaballs | meta_vu (+ EE tunnel) | ~15k tri + 2k + 52k points | 3.2 M [e] | 0.85-0.95 M | ~3 M [e] | dest-alpha blend, perspective, bilinear, z | ~1.28 MB |
| greetings | none | 1,300 sprites | 0 | 5.6-6.3 M | ~6 M point | additive | 16 K + font |
| kaleidoscope | mesh_vu | ~73k tri (~570 instances) | 3.2 M | 1.0-1.3 M [e] | 3-4 M | alpha, bilinear, z | 64 K |
| mesh test | none (EE) | 6,210 tri | 0 (EE 2-4 M) | 3.2 M (15-pass glow) | 10.4-12.9 M | additive glow x12 (RGB), bilinear, z | 256 K + 2 x 640 K |

The overlay glitch adds ~0.25 M px a frame to most parts. Greetings' fill was re-derived by hand (1,300 boxes of mean
area ~4,500 px: 5.8 M px). Not used anywhere: alpha test, mipmaps, Gouraud-textured; perspective-correct texture
only in the metaball tunnel and cube faces.

What it asks of PEREGRINE at 111.1 MHz / 50 fps (2.22 M clocks a frame):
- **Fill**: ~1.5 px/clk for the glow parts and 2.8 for greetings at 640x256; **~0.6 and ~1.1 px/clk at 320x200**.
  One bilinear sample a clock is enough at 320x200, never at 640x256: the port is 320x200 (base camps).
- **Z** in 6 of 8 parts; **render-to-texture** and full-screen feedback passes (glow, motion blur) in 4.
- **VU work**: the heavy parts need 3.2-4.1 M VU1 cycles a field; two VUs at 111 MHz give 4.4 M cycles at PS2-VU
  IPC, so a VU must do a 4-lane MAC an instruction, and the port cuts subdivisions as the NTSC build did.
- **Number format: revised.** The study said "S3 must be f32 SIMD". Read part by part, none of the maths needs f32
  except the metaball tunnel's 1/z (no near plane); the rest is Q16 with DIV / RSQRT [e, from the source reading;
  three Q16 overflows in the source are scale constants that can be removed]. Q16 4-lane MAC first; an f32 scalar
  FPU in the VU is an option, not the base.
- **Texture memory**: all source art fits 8-bit in 64 KB pages except two 512^2 textures (256 KB: 4-bit or halved);
  full-screen feedback surfaces never fit on chip at 640x256, one 8-bit (62.5 KB) or 16-bit (125 KB) at 320x200.

## 3. Resources per scenario (OOC on the xc7z020, 9 ns = 111.1 MHz, placed and routed)

Sizing kernels are lint-checked Verilog, never simulated, kept LOCAL in `prototypes/peregrine_3d/sizing/`
(`run_ooc.sh`); cores are the vexgen netlists measured by improvements 3 and 5. LUT / FF / RAMB36 tiles / DSP / WNS:

| scenario | block | LUT | FF | BRAM | DSP | WNS ns |
|---|---|---|---|---|---|---|
| S1 | ZM-X v2 packed SIMD in ZIGGY (Zmx2E vs ZmxE, D$ 16 KB) | +194 | +42 | 0 | 0 | +0.655 |
| S2 today | CHISEL v2 (zm_blit), synth only | 4,257 | 2,883 | 0.5 | 24 | +0.265 |
| S2 | triangle setup kernel (area, 1/area, 4 attribute gradients, 3 edge dividers) | 1,127 | 697 | 0.5 | 35 | -2.05 (needs 2 more stages) |
| S2 | pixel pipe kernel (perspective, 128 KB texture pages + 4 CLUTs, bilinear, modulate, blend), 1 px/clk | 3,251 | 434 | 34.5 | 11 | -0.69 (one more stage) |
| S2 | + z-buffer 320x200x16 on chip | +56 | +145 | +32 | 0 | -0.86 |
| S3 | VU core = BARD-class VexRiscv (D$ 16 KB) | 1,721 | 1,240 | 12 | 4 | +0.363 |
| S3 | VU core with an f32 FPU (BARD FPU, D$ 32 KB) | 3,653 | 3,096 | 17.5 | 6 | +0.233 |
| S3 | 4-lane Q16 MAC + dot4, 32 x 128-bit vector registers | 497 | 448 | 6 | 16 | -0.30 |
| S4 | fixed transform + project + outcodes, 1 vertex a clock | 645 | 395 | 0.5 | 31 | +0.354 |
| S4-lite | the same as a GTE-style instruction (3 multiplies a clock) | 743 | 675 | 0.5 | 19 | -0.02 |

Negative-slack kernels are lower bounds: their LUT/DSP move little once pipelined. The pixel pipe's lerps sit in
LUTs (~1.7k); on DSPs they would cost ~12 DSP instead. DSPs are not the limit (the 7020 has 220; improvements 3+4+5
use ~81).

## 4. BRAM: an allocation under the ~75 free tiles

With improvements 3+4+5 landed ~75 RAMB36 are left (84 if the f64 core keeps KESTREL's 16 KB D$). The brief's ~80
(two 32 KB scratchpads 16 + texture 32 + z 32) does not fit with the VU cores' own instruction memory. Proposal:

| use | size | tiles | why |
|---|---|---|---|
| z-buffer | 320x200x16 | 32 | Aura's z in 6 parts; every z test is a read + a write that would otherwise go to DDR at random |
| texture pages | 64 KB (one 256x256 8-bit page) + 4 CLUT copies | 18.5 | every Aura texture but two fits a 64 KB page; a second page (+16) when the f64 core frees 9 |
| VU1 (async) | 8 KB program + 16 KB data, double-buffered halves | 6 | descriptor jobs stream through; DMA in / out |
| VU0 (sync, macro mode) | 4 KB program + 8 KB data | 3 + regs | small: ZIGGY's helper, works on ZIGGY's data |
| vector registers | 2 x 32 x 128 bit | 12 (6 each; LUTRAM would save them) | |
| **total** | | **~72** | ~3 tiles of margin |

The racer gains from none of the three memories (flat fill, painter's order); it gains from the setup (F) and the
transform offload (C + A). The z-buffer is the first to drop if the budget shrinks (Aura's z parts can sort).

## 5. The VU ISA

**RISC-V + ZM-X** (the lead's recommendation stands, now measured): a BARD-class VexRiscv is 1.7k LUT / 4 DSP and
closes 111.1 MHz with +0.36 ns; the 4-lane Q16 MAC + dot4 is +0.5k LUT / 16 DSP; one toolchain (Zig/GCC), the
BARD-jobs plumbing for VU1's descriptor ring, and the software model in the machine wasm is the same RISC-V code.
Own microcode would buy dual issue (PS2 VU: upper FMAC + lower DIV/load a cycle); the measured Aura budgets say a
4-lane MAC an instruction is what matters, which ZM-X gives. f32 stays optional (+1.9k LUT, section 2).

## 6. Decision and phase B

- **Gate settled: S2 first.** On the board the transform is 15-23 % of a frame (section 1), the fill's CPU setup is
  larger in every frame measured, and CHISEL's own span writes are 5-17 % of F. The transform does not dominate, so
  S4's rigidity is not earned; S3 follows S2, as the study's rule says.
- **Aura agrees**: nothing on the VU side matters until blend, bilinear, z and ~1 px/clk exist.
- **Phase B order**: (1) triangle setup in CHISEL with flat, Gouraud and affine spans, fed with screen-space vertices,
  replacing the racer's CPU edge walk; (2) the z-buffer and texture pages; (3) blend + bilinear; S1's dot3 in ZIGGY
  as the cheap transform cut meanwhile; then S3 (the VUs).

## 7. Phase B step 1, measured (29 Nov): the polygon span generator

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
