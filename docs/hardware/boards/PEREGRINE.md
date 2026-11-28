# PEREGRINE: what differs from KESTREL

PEREGRINE is the ZigMachine on the **same MicroPhase Z7-Lite PCB** as KESTREL, with a Zynq XC7Z020-1CLG400C
instead of the XC7Z010. Everything not listed here is KESTREL's: the cart ABI (`docs/hardware/ABI_RULES.md`,
one for both boards), the SD card layout, glass, the kernel and rootfs, the SoC's RTL. The board directory
`fpga/boards/microphase_z7_7020/README.md` has the build commands, the boot-chain evidence and the day-1
checklist; `PEREGRINE_IDEAS.md` (here) is what the extra fabric might go to (R84, R85).

## The chip

| | KESTREL (XC7Z010-1) | PEREGRINE (XC7Z020-1) |
|---|---|---|
| LUT / FF | 17,600 / 35,200 | 53,200 / 106,400 |
| Block RAM (RAMB36) | 60 | 140 |
| DSP48E1 | 80 | 220 |
| PL I/O banks | 34, 35 (HR) | 34, 35 (HR) + 13 (HR, not wired to anything the board file names) |
| PS | dual Cortex-A9, 512 MiB DDR3 (one MT41J256M16) | the same |
| IDCODE | 0x03722093 | 0x03727093 |
| openXC7 chipdb | pinned (`make toolchain`) | none yet: Vivado only |

## The build

- `make BOARD=peregrine ...`: the part, `board.xdc` (KESTREL's, every ball checked on both chips by
  `fpga/tools/board_xdc.py`) and `fpga/build/peregrine/`.
- The release SoC's parameters are `fpga/soc/boards.py` `Board.soc`. Today PEREGRINE's are KESTREL's v1.3
  (ZIGGY I$/D$ 16 KiB 2-way + f32 FPU + ZM-X, BARD SndNdD16Dyn8Sx, CHISEL, posted stores, prefetch refills,
  sys 100 / comp 125 MHz, the `fit_timing` directives). Each change for PEREGRINE is a new `SocParams`
  value, measured first (R85).

## The boot

- **`BOOT.BIN` is the one part-specific boot file.** zeST's image embeds a bitstream its FSBL loads
  before U-Boot; the 7010's fails on a 7020. PEREGRINE boots zeST's `z7lite_7020/boot.bin` (or plan A's
  SPL image, which carries no bitstream). `fpga/tools/card.py stage --boot-dir` refuses the wrong one.
- `zigmachine.bit` is per board (U-Boot refuses a .bit for the other part); `KESTREL/BOARD` says
  `peregrine`, and a card staged for one board refuses to install on the other.

## The first PEREGRINE bitstream (KESTREL's SoC on the 7020)

`make BOARD=peregrine bitstream`, 24 Nov 2026 (branch feat/peregrine-prep, Vivado 2026.1, `fit_timing`:
AreaOptimized_high synthesis, so the LUTs are the area-optimised count; a default synthesis was ~1,100 LUT
more on KESTREL). 40 min, placed and routed first try, every constraint met. The .bit is 4,045,766 bytes
(KESTREL's ~2 MB), IDCODE 7z020.

| Resource | Used | 7020 total | % | Free | On the 7010 (its totals; slices from its 10-11 Nov builds; BRAM/DSP: the same netlist, inferred) |
|---|---|---|---|---|---|
| LUT after synthesis | 17,018 | 53,200 | 32.0 | 36,182 | 17,600 total: the 7010 is full |
| LUT placed | 15,823 | 53,200 | 29.7 | **37,377** | |
| of which LUT as memory | 866 | 17,400 | 5.0 | | |
| Flip-flops | 15,934 | 106,400 | 15.0 | 90,466 | |
| Slices | 6,515 | 13,300 | 49.0 | 6,785 | 4,400 / 4,400 (100 %) |
| Block RAM (RAMB36 tiles) | 44 | 140 | 31.4 | 96 | 44 / 60 |
| DSP48E1 | 72 | 220 | 32.7 | 148 | 72 / 80 |

| Clock | Period | WNS (setup) | WHS (hold) | KESTREL |
|---|---|---|---|---|
| sys (ZIGGY, bus) 100 MHz | 10 ns | **+0.352 ns** | +0.018 | +0.011 ns (11 Nov lut-diet build, one seed) |
| comp (FRESCO) 125 MHz | 8 ns | +0.553 ns | +0.029 | |
| pix 40 MHz | 25 ns | +1.178 ns | +0.061 | |
| pix5x 200 MHz | 5 ns | +0.555 ns | +0.168 | |
| crossings (worst: sys -> comp) | | +1.271 ns | | |

TNS 0 on 46,893 endpoints, THS 0. On the 7020 the same SoC uses under a third of the fabric and closes 100 MHz
with +0.35 ns of setup slack where KESTREL had +0.01. R85's budget: ~36,000 LUT, 96 RAMB36 and 148 DSP
free before anything is taken out, and the timing slack says sys above 100 MHz is worth a sweep (`--sys-mhz`, a `SocParams` field).

## ZIGGY on PEREGRINE: a bigger D$ and ZM-X v2 (R85 improvement 3, 28 Nov)

Branch `feat/peregrine-ziggy`. Both are new `SocParams` values (`soc/board_soc.py` `ziggy_core(kib, ways, zmx2)`,
the netlist name; KESTREL's defaults give its own core string). The release pointer (`soc/boards.py`) is still
KESTREL's SoC until the board plan below passes. Netlists: `make -C fpga vexgen-peregrine`.

### What the D$ is worth (measured without the board)

KESTREL's ZIGGY D$ is already 16 KiB 2-way (v1.3), so the candidates are 32 and 64 KiB at 2 or 4 ways, 32-byte
lines (the refill path and `cycles/bdinval.h` assume them). The whole-cache sweep scales with sets: 32 KiB 4-way
keeps today's 256 sets (and the per-frame vplan flush's cost); 32 KiB 2-way and 64 KiB 4-way double it.

Kernels (`tests/test_zmx_bench.py`'s loops on the core, Verilator, a ~48-cycle line miss; refills a frame):

| kernel | D16w2 (today) | D32w2 | D32w4 | D64w4 |
|---|---|---|---|---|
| roto256, 64 KiB texture | 10.2 c/px, 1,410 | 9.8, 980 | 9.8, 1,000 | 9.3, 400 |
| voxel256, 2 x 64 KiB maps | 0.744 Mc, 1,590 | 0.663, 40 | 0.662, 10 | 0.661, 0 |
| roto64 / roto128 / voxel128 | resident: no change | | | |

Carts (`fpga/tools/dcache_trace.py`: the cart's wasm2c code natively, every load into a model of five geometries,
the per-frame flush on; refills a frame after 60 boot frames, 300 frames; a refill is ~48 cycles):

| cart | loads/frame | D4 | D16w2 (today) | D32w2 | D32w4 | D64w4 |
|---|---:|---:|---:|---:|---:|---:|
| sb_spike | 371,426 | 25,189 | 19,243 | 18,872 | 18,887 | 18,726 |
| skystrike | 41,942 | 4,659 | 4,624 | 4,589 | 4,588 | 4,533 |
| racer | 49,629 | 2,296 | 1,256 | 1,182 | 1,179 | 1,145 |
| polkadots | 38,699 | 1,444 | 1,227 | 1,212 | 1,210 | 1,202 |
| rno_natrium | 86,740 | 1,612 | 1,016 | 1,003 | 1,001 | 995 |
| ziggy (ROTO 128, its first scene) | 59,287 | 41,424 | 800 | 545 | 630 | 544 |
| chisel_v2, obj, mpp_truecolor, union_beatdis, lockbuster2, falcon_ays, replicants_emlyn | < 11,200 | <= 237 | <= 212 | | | <= 198 |

badapple, badapple_poly and stniccc did not run in the host's default (11-13 loads a frame: they wait for a disk
or a key), and obj (1,465) and falcon_ays (854) show only their first, light scene; ziggy's D4 count moves with the
rotation (14,274 over frames 600-1200), its D16w2+ counts stay a few hundred.

So the real carts gain at most ~250 refills a frame (ziggy ~255, racer ~75-110: ~0.01 Mc of a 1.67 Mc frame); sb_spike and
skystrike stream and no cache holds them. Without the per-frame flush (`--no-flush`) the bigger caches would keep
more (rno_natrium D16w2 910 -> D64w4 6, polkadots 1,109 -> 14): the flush, not the size, is what caps the D$ there.
The model leaves out the wasm2c C stack, the machine and ROM modules and the firmware, and its victim is random.
Verdict: **D32w4** (+5 RAMB36, sweep unchanged) is cheap and helps the 64 KiB texture/terrain class 4-11 %; it is
not a frame-rate lever for today's shelf.

### ZM-X v2: four byte-lane ops (docs/project/DECISIONS.md 2026-11-28)

`min8u`, `max8u`, `key8` (`a != 0 ? a : b`), `perm8` (a 4-lane swizzle), funct7 8..11, written from MEMORY.
Measured on the loops they were chosen for (`tests/test_zmx2_bench.py`, 320x200): racer's shadow darken 5.42 ->
4.88 c/px, a colour-keyed sprite 9.63 -> 5.67, big-endian words 5.38 -> 3.67. A cart reaches them through
`rom/sdk/zmx.zig` (`zmMin8u` ...), twins in rom.wasm (browser, node, native host: the same integers, pinned by
`rom_abi_check.mjs`); a PEREGRINE card image is built ZM_ZMX2 (default: the board's core name says `Zmx2`), so
KESTREL's images keep calling the ROM. Note: two buffers exactly 1 MiB apart ran key8 at 28 c/px on both D16w2
and D32w4 (off that stride 5.7): place a sprite sheet off a power-of-two distance from the plane it is keyed over.

### Out of context (Vivado 2026.1, xc7z020, the core alone, placed and routed at 10 ns)

| core | LUT | FF | RAMB36 | DSP | WNS |
|---|---:|---:|---:|---:|---:|
| I16w2D16w2SealFpuZmxE (today's) | 4,123 | 3,237 | 12.5 | 6 | +0.477 |
| I16w2D32w2SealFpuZmxE | 4,173 | 3,238 | 16.5 | 6 | +0.736 |
| I16w2D32w4SealFpuZmxE | 4,199 | 3,247 | 17.5 | 6 | +0.569 |
| I16w2D64w4SealFpuZmxE | 4,239 | 3,248 | 25.5 | 6 | +0.312 |
| I16w2D16w2SealFpuZmx2E (v2) | 4,317 | 3,279 | 12.5 | 6 | +0.655 |
| I16w2D32w4SealFpuZmx2E (both) | 4,396 | 3,281 | 17.5 | 6 | +0.427 |

### The SoC on the 7020 (`make BOARD=peregrine bitstream`, `fit`, one variant at a time)

Baseline: day 1's release (feat/peregrine-day1-bits 605088af, KESTREL v1.3 + ASTROLABE). Bits, reports and
MD5SUMS: `prototypes/peregrine_day1/ziggy/` (local).

| variant | sys MHz | LUT placed | slices | RAMB36 | DSP | sys WNS / WHS | comp WNS | pix / pix5x WNS |
|---|---|---:|---:|---:|---:|---|---|---|
| baseline (D16w2, ZM-X v1) | 100 | 15,941 (29.96 %) | 6,538 (49.2 %) | 45 | 72 | +0.472 / +0.029 | +0.602 | +1.200 / +1.575 |
| D32w4 | 100 | 15,976 (+35) | 6,532 | 50 (+5) | 72 | +0.294 / +0.025 | +0.597 | +1.209 / +1.433 |
| ZM-X v2 (D16w2) | 100 | 15,993 (+52) | 6,602 | 45 | 72 | +0.436 / +0.019 | +0.268 | +1.200 / +1.879 |
| **D32w4 + ZM-X v2** (recommended) | 100 | 16,041 (+100) | 6,463 | 50 (+5) | 72 | **+0.548** / +0.024 | +0.522 | +1.200 / +1.901 |
| D32w4 + ZM-X v2 | 111.1 (1000/9) | 16,217 | 6,702 | 50 | 72 | **+0.121** / +0.023 | +0.246 | +1.178 / +1.367 |

Every run met every constraint (TNS 0, THS 0). At 100 MHz all three clear the +0.2 ns release bar; the spread
(+0.29 .. +0.55) is placement noise of the same order as the variants, and the worst sys path of the 100 MHz builds
is BARD's (ZmSnd decode -> execute), not ZIGGY's. At 111.1 MHz (the card's clock since 28 Nov, PEREGRINE_SYS111:
+0.111 ns, its worst path ZIGGY's I$ fetch) the recommended variant closes with +0.121 ns: worst ZIGGY's FPU
scoreboard (whose cone runs through the D$'s stall logic), then the audio mixer (+0.131), then the I$ fetch
(+0.194, better than the card's). Through ZM-X v2's logic the worst path has +0.495 ns, to the register file
+0.526, from the D$ +0.526 (`report_timing` on the routed checkpoint). The +0.121 path starts at writeback's
FPU_FORKED and runs through the D$'s stage-hold and way RAM enables (the ways' tag and data enables, four of each
now) into the FPU commit and its scoreboard: the stall network, which a 4-way D$ loads more, not the way-hit or
data mux. One seed, and no D16w2 run at 111.1 to separate the D$ from noise. It is under the +0.2 bar, like the
card's own 111.1 bit: that bit is marked below-bar in prototypes/peregrine_day1/ziggy/, and a seed or `fit_timing`
sweep (or v2 alone on D16w2, the fallback, which keeps two ways) comes before it replaces the card's.

### Board plan (for Matt: the lead uploads, the OSD is read)

1. Upload `zigmachine_r85_d32w4_zmx2_100mhz.bit` (+0.548 ns) or the below-bar `_111mhz` one to PEREGRINE's card.
   Step 2 runs on the card's current system image and carts (they need neither v2 nor table 1.29). For the
   `ZM ZMX2 1` boot line, a system image from this branch (table 1.29) is needed, and at 111.1 MHz also
   feat/peregrine-sysclk's firmware half (474ce09e: the firmware measures sys, glass scales by it): merge both first.
2. Regression and the D$, against the card's 111.1 bit, OSD fps (or `fpga/tools/board_fps.py`), the same scene
   each time: ZIGGY (ROTO 256 and VOXEL: the 64 KiB classes, expect a few % better), RNO Natrium, Kestrel
   Racing's bench lap, sb_spike, polkadots, skystrike (expect equal: the model says they stream). Any drop is a bug.
3. ZM-X v2 has no cart user yet: a card cart image built `BOARD=peregrine` with a v2 core as BOARD_CPU_CORE turns the
   imports into instructions. The first showcase is a follow-up (racer's shadow darken behind a knob, a keyed-sprite
   bench); until then step 1's boot line is the proof the ops are in the silicon.
4. KESTREL: nothing to measure. Its gateware is identical; after its system image moves to table 1.29 its boot log
   adds `ZM ZMX2 0`.

KESTREL identity (`prototypes/peregrine_day1/ziggy/kestrel_identity/`): its release `.v/.tcl/.xdc/csr.json` generated
before and after this branch differ only in LiteX's sha/date lines, the hierarchy comment's order (which varies run to
run) and the out path; `csr.json` and the `.xdc` are byte-identical, and its core regenerates byte for byte from the
changed Scala (bar the git-hash comment).
