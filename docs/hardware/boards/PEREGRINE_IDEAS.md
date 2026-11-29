# PEREGRINE: ideas for KESTREL's big brother

PEREGRINE is the next ZigMachine console: the same machine on a **Zynq 7020** (MicroPhase Z7 board,
ordered 14 Nov 2026, about six weeks away), named after the fastest falcon. Against the 7010:
~53,200 LUTs vs 17,600, 220 DSP vs 80, ~2.3x the block RAM, the same dual Cortex-A9.

The list started on 14 Nov ("nothing to plan for now"), ordered by what KESTREL suffered most from.
**The board arrived on 28 Nov** and runs KESTREL's software (docs/hardware/boards/PEREGRINE.md); the
ideas below now feed the improvement order in ROADMAP R85. Add ideas as they come, with who/when and
the KESTREL evidence behind them.

## Where it stands (28 Nov)

| Order | Improvement (Matt 28 Nov: "1, 3 then 4", then f64, the two VUs) | Ideas below | State |
|---|---|---|---|
| 1 | Sys clock above 100 MHz | 1 | 111.1 MHz on the card (R97: +11 % CPU, ~+6 % DDR-bound, ~+2 % planes); 125 parked |
| 2 | ZIGGY D$ beyond 16 KB + packed SIMD in ZM-X | 1, 2 | in progress (feat/peregrine-ziggy) |
| 3 | A cheaper FRESCO plane (row accumulated on chip: ~60 % of a later layer is DDR row I/O) | 3 | brief ready |
| 4 | f64 in hardware on ZIGGY (VexRiscv FpuPlugin withDouble) | 1 | brief ready |
| 5 | The two VUs (VU0-like sync + VU1-like async) with CHISEL triangle setup | 2 | study: docs/hardware/studies/PEREGRINE_3D_UNIT.md |
| 6 | CHISEL shadow-darken op (Kestrel Racing) | 2 | queued |
| 7 | 125 MHz (R97) | 1 | parked |
| 8 | First-class true colour (Matt 29 Nov): 7a FRESCO blend modes + TC key, ZM-X v3 RGB565 ops; 7b CHISEL writing RGB565 | 2, 3 | 7a built (feat/peregrine-tc7a, one bit at 111.1 MHz), board test pending; 7b next |

## The studies (23-24 Nov), where they live

| Topic | Where |
|---|---|
| The 3D unit S0-S4: the VUs as RISC-V + ZM-X (S3) vs custom fixed T&L (S4) vs a GTE-style ZM-X variant; CHISEL as the rasterizer (S2); Aura for Laura as the dream target | `docs/hardware/studies/PEREGRINE_3D_UNIT.md` |
| Sound: many BARD cores and a stronger BARD (FPU, bigger D$), no hard sound chips | ROADMAP R84 |
| The LUT budget: FRESCO, the 3D unit, f64, ZIGGY (packed SIMD, D$/prefetch, no RVV) | ROADMAP R85 |
| The embedded ST (PS2-with-a-PS1 style): fx68k + MiSTer's ST chipset (shifter/MMU, blitter, YM, MFP), ~10-15k LUT, its screen as a FRESCO plane | ROADMAP R86 |
| USB audio out (KTMicro dongle) | ROADMAP R88 |
| Board bring-up, the boot chain, the sys-clock sweep | `docs/hardware/boards/PEREGRINE.md` |

Board facts from day 1: the ARM is 666.7 MHz (the -1 grade; the chip's marking shows no grade, so no
-2 gamble); USB host works (keyboard, mouse, floppy, the Wi-Fi dongle after R95's fix).

## 0. The rule: compatible first

- Every KESTREL cart runs unchanged on PEREGRINE. New capabilities are new system-table entries a
  cart can probe; a cart that uses them says so and falls back (or refuses cleanly) on KESTREL.
- The same tools, gate and SD card layout; one source tree, two board targets.

## 1. Room to breathe (the 7010's pain)

- **Timing margin before features.** KESTREL sits at 100 % slices; every feature fought timing
  (the last closures needed Fable). Spend the first LUTs on margin, then aim ZIGGY above 100 MHz
  (150 MHz?).
- **The FPU at full speed** with no clock-domain tricks, and **f64 in hardware on ZIGGY**: most
  of ASTROLABE's round trips go away (RAYTRACE's ASTROLABE mode was estimated slower than f32
  because of them).
- **A bigger ZIGGY RAM window** (128-256 MiB; KESTREL's 32 MiB is a parameter, see the ROADMAP
  row "ZIGGY RAM window 32 -> 64 MiB"): whole demos (Rift's 30 MB) load at once.
- Bigger caches (ZIGGY D$ beyond 16 KB, I$), now that block RAM is less tight.

## 2. 3D: where Suicide Barbie lost

The sb_spike measured why: the PSP lights and blends textured triangles for free, KESTREL doesn't.
- **CHISEL 3D**: perspective-correct spans, **Gouraud lighting**, **blended textured triangles**
  (additive, alpha, modulate).
- **A depth buffer** (no more precomputed draw orders, which Rift needed).
- **A triangle setup engine**: ZIGGY sends vertices, CHISEL walks edges and spans.
- **AFFINE / MAP onto true-colour planes** (missing on KESTREL: texturing falls back to the CPU).

## 3. Compositing (FRESCO)

- **8 planes instead of 4**, and the per-plane cost down.
- **Alpha on true-colour planes** (KESTREL's are opaque; only 8-bit planes blend). 7a (29 Nov): a colour key and
  ADD / SUB / MUL blend modes on every plane (HW 1.22.0).
- **Hardware sprites** (Amiga / Neo Geo style), so many moving objects stop costing a plane or a
  redraw each.
- **720p output** if the HDMI path allows, with clean scaling of the 320x200 / 640x200 / 640x480
  modes.

## 4. Sound and coprocessors

- **BARD with an FPU and a bigger D$** (the combo13 trial that did not fit), or **a second BARD**
  for jobs only (KESTREL gives a job ~100k cycles a turn between music renders).
- **The clean-room YM2612 in hardware** (FM with no CPU; the Gens spike proved FM on BARD), and
  SID / POKEY next to the YM.
- **A fast ZIGGY <-> ARM path** (ACP or on-chip shared memory): ASTROLABE from ~18 us a call to
  ~1 us, and glass serving big data (streamed demos) quickly.
- **A DSP56k-like coprocessor**: the Falcon nod.

## 5. The rest

- **Ethernet** if the board has it (ZIGNIC over a cable, not only Wi-Fi), **USB host** for real
  pads and keyboards.
- The boot work carries over: the fast boot (no phantom PHY stall), Wi-Fi at boot, the WINDHOVER
  splash, and a splash from U-Boot (the zeST study's option B).

## Log

- 14 Nov 2026 (Matt + Claude): first list; name PEREGRINE (GYRFALCON "too similar").
- 28 Nov 2026 (Matt + Claude): the board arrived; KESTREL's card and SoC run on it (day-1 checklist all
  green); the improvement order above; two VUs decided; 111.1 MHz kept.
