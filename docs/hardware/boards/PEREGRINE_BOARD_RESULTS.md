# PEREGRINE: board results

Measurements Matt read on the PEREGRINE board itself (the Zynq 7020, `PEREGRINE.md`), kept apart from
PEREGRINE.md, which is over the 200-line rule. Each section names the bitstream and how the figure was read.

## Bit A, 29 Nov 2026

PEREGRINE combined bit A: sys 111.1 MHz, bitstream md5 `2ed2f3a7`, BARD with the f32 FPU and a 32 KB D$, CHISEL
with the POLY op; no f64 on ZIGGY (RAYTRACE's key 6 says it needs PEREGRINE's f64 FPU). The bit's full recipe:
`prototypes/peregrine_day1/combined/README.md` (local, not committed): ZIGGY I16w2D32w4SealFpuZmx2E, BARD
SndNdD32Dyn8SxFpu, FRESCO OVERLAP=3, CHISEL POLY=1, preset PEREGRINE_ALL_SYS111.
The system image measures the sys clock at boot, so `hostMicros`, and every px/s and fps below, are real time.

### BARD's load per music format (SysInfo)

Read by Matt with SysInfo (cart 91) while a file of each format played, the same build of the sound page on
both boards:

| format | KESTREL (100 MHz, BARD without FPU) | PEREGRINE bit A (111.1 MHz, BARD f32 FPU + 32 KB D$) |
|---|---|---|
| SNDH | 7 | 8 |
| SAP | 6 | 6 |
| XM | 15 | 15 |
| HIP | 17 | 15 |
| KT | 70 | 70 |
| SID | 66 | 75–80 (the max Matt read) |
| VGZ | 52 | 53 |

- BARD's FPU and its bigger D$ show **no measurable gain on any format yet**: today's players are integer by
  design, so the FPU has nothing to do.
- SID reads ~15 % heavier on PEREGRINE; the two readings may differ in kind (the max on PEREGRINE, the
  current value on KESTREL).
- **Matt's decision (29 Nov)**: BARD on PEREGRINE KEEPS the f32 FPU (there are LUTs to spare, and it is there
  for future float players); the 32 KB D$ goes back to 16 KB (it gains nothing, and its BRAM goes to the 3D
  pipeline): core `SndNdD16Dyn8SxFpu`. Still open (ROADMAP R101): the sound bench (`make snd-bench` overflows
  BARD's 2 MiB code region by 9.5 KB) and whether SysInfo's BARD % is time- or cycle-based at 111.1 MHz.

### RAYTRACE (cart 84)

| maths | bit A (111.1 MHz) | day 1 (100 MHz) | |
|---|---|---|---|
| Q16.16 (key 1) | 4,425 px/s | 3,873 px/s | +14 % |
| f32 (key 2) | 9,215 px/s | 8,059 px/s | +14 % |
| ASTROLABE (key 3) | 2,218 px/s | 2,186 px/s | +1.5 % |

The ZIGGY maths gain +14 %: the clock gives +11 % (111.1 / 100), the 32 KB D$ the rest. ASTROLABE's
batches run on the ARM, so its rate hardly moves with the fabric's clock.

### RACER with CHISEL POLY

The fill through POLY against the CPU-set-up AFFINE fill, on DXBAY: `docs/hardware/studies/PEREGRINE_3D_PHASE_B.md`
section 3 ("On the board, 29 Nov"): fill −52 %, the frame −15 %, 25.9 → 30.1 fps.
