# PEREGRINE: what differs from KESTREL

PEREGRINE is the ZigMachine on the **same MicroPhase Z7-Lite PCB** as KESTREL, with a Zynq XC7Z020-1CLG400C
instead of the XC7Z010. Everything not listed here is KESTREL's: the cart ABI (`docs/hardware/ABI_RULES.md`,
one for both boards), the SD card layout, glass, the kernel and rootfs, the SoC's RTL. The board directory
`fpga/boards/microphase_z7_7020/README.md` has the build commands, the boot-chain evidence and the day-1
checklist; `PEREGRINE_IDEAS.md` (here) is what the extra fabric might go to (R84, R85). What Matt measured on the
board (BARD per format, RAYTRACE, the racer's POLY) is in `PEREGRINE_BOARD_RESULTS.md`.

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

## A faster sys clock (R85, 28 Nov 2026, branch feat/peregrine-sysclk)

**What the clocking allows.** One PLLE2 off the 50 MHz oscillator makes sys, comp 125, pix 40 and
pix5x 200 MHz. Only a 1 GHz VCO makes the last three exact, so sys is 1000/N MHz: 111.1 (N = 9),
125 (N = 8, which equals comp, so `Z7CRG` merges the two into ONE clock: a structurally different
build), 142.9 (N = 7). 112.5 MHz is not on this PLL. `soc/zm_clock.py pll_exact` now refuses a clock
that LiteX would only have met within its 1 % margin.

**What derives from sys** (the generated Verilog/Tcl/csr diff, PEREGRINE 100 vs 111.1, is exactly this):
the PLL's CLKOUT0 divide, the audio core's 44.1 kHz and 2 MHz rates (`SR_*`/`YM_*`, now exact fractions
of 1 GHz / 9: 3969/10^7 and 9/500), the `set_max_delay` into sys (9 ns), and LiteX's
`CONFIG_CLOCK_FREQUENCY` (read by no firmware). KESTREL's generated .v/.tcl/.xdc/csr.json are identical
before and after (modulo dates, out dir and the hierarchy comment's order).

| sys | Directives | WNS sys | WHS sys | TNS / THS | comp WNS | pix / pix5x WNS | worst crossing | LUT placed | FF | Slices | BRAM | DSP | .bit md5 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 100 (day-1 release, 605088af) | fit | +0.472 | +0.029 | 0 / 0 | +0.602 | +1.200 / +1.575 | +1.588 (sys->comp) | 15,941 | 16,107 | 6,538 (49.2 %) | 45 | 72 | (build/peregrine/release) |
| 111.1 | fit | **+0.111** | +0.033 | 0 / 0 | +0.581 | +1.209 / +1.920 | +1.660 (sys->comp) | 16,105 | 16,226 | 6,656 (50.1 %) | 45 | 72 | 92d584f4f292944f0e21cbac3f4c2997 |
| 111.1 | fit_timing | +0.029 | +0.037 | 0 / 0 | +0.430 | +1.209 / +1.920 | +1.651 | 16,106 | 16,226 | 6,661 (50.1 %) | 45 | 72 | 5007628dee6babf239d734ff2b4c1250 |
| 125 | not run | | | | | | | | | | | | |

One seed each, Vivado 2026.1. Both 111.1 bitstreams meet every constraint, but neither has the +0.2 ns
margin R85 asked for, so **PEREGRINE's release stays at 100 MHz** (`Board.soc` unchanged);
`soc/board_soc.py PEREGRINE_SYS111` is the 111.1 MHz SoC as a parameter set, and the two .bit files are
in `prototypes/peregrine_day1/sysclk/` (with their timing and utilisation reports, MD5SUMS) as an
experiment for the board. 125 was not run: at 111.1 the worst paths already need ~8.0-8.5 ns of the 9.

**The worst sys paths** at 111.1 (`fit`): ZIGGY's I$ fetch data to the register file's BRAM address
(8.05 ns, 10 LUT levels, 79 % route), the audio PCM volume DSP into its LUTs (8.46 ns, DSP48 + 3 LUTs,
59 % logic), the audio mixer's saturation (8.08 ns, 5 CARRY4). At 100 MHz they were the PCM DSP, ZIGGY's
dBus to the register file and CHISEL's `is_tri` reset fan-out. The next levers: a performance (not area)
synthesis, which the 7020's 50 % slices allows (`explore` / `closure`, not yet run); then RTL: a register
after the PCM DSP and in the mixer's saturation (results unchanged, a cycle of latency), and ZIGGY's
decode-to-regfile path is VexRiscv's own.

**The time bases** (one image for every clock):

| What | Derives time from | At N MHz |
|---|---|---|
| Audio pitch, YM clock, sample rate | the bitstream's `SR_*`/`YM_*` (exact of the true sys) | right on any bit; old images unaffected |
| HDMI audio, video timing, OSD fps (glass `beats.zig`, `board_fps.py`) | pix 40 MHz, the ARM's clock | unchanged |
| `env.hostMicros` (benchmarks; badapple's film, racer/st_replay audio clocks, SDL ports' audio feed, sidwizard's pacer; the KOS/net/disk timeouts) | the board image measures N at boot over two VBLs (`fpga/cycles/bclock.h`), micros = cycles x N / 1000 | right with an image built from this branch; an OLDER image on a 111 bit runs these carts 11 % fast |
| Glass's frame budget (Shift+F11) and music load | the firmware's word at window end - 0x308 (`SYSCLK_TAG \| N`, `glass/src/sysclk.zig`) | right with new glass + new images; 100 MHz assumed for an old image |
| `zg.mp3Status(.load)` (bsndinfo.h `load_pm`), the bench carts' frame-cycle constants, CHISEL's 1 s timeout, BARD's 1 ms job slice | cycles at an assumed 100 MHz | residual: read 11 % high / slices 11 % shorter; display or bench only |
| UART | the PS's (the PL UART is a stub) | unaffected |

Trap codes of the new boot measurement (`CART_STATE` = TRAPPED | code << 8): `0xC10000` no VBL in 20 Mc,
`0xC2xxxx` a frame of xxxx thousand cycles that names no N (build that bitstream's images with `ZM_SYS_MHZ`).
It runs on KESTREL's images too and has not yet run on silicon (the sim keeps its constant: two VBLs
are minutes at 10 kHz).

**Board plan (100 vs 111.1, the same card).** The card needs program images and glass built from this
branch (an older image on the 111 bit runs `hostMicros` carts 11 % fast). Boot each bit with the
same card; the image's boot measures the clock, so nothing else changes.
- Expect the gain only where ZIGGY or CHISEL is the limit: FRESCO stays at 125 MHz and DDR latency is
  fixed in ns, so plane-bound and memory-bound carts gain less. OSD fps (or `fpga/tools/board_fps.py
  --only ...`) on: a CPU-bound cart (raytrace or raytrace_f32's px/s, the `_f32` twins, racer's bench lap),
  a CHISEL-bound one (lockbuster2, a CHISEL fill/blit-heavy screen), a plane-bound one (mpp_truecolor,
  4 planes) and one under 60 at 100 MHz (skystrike in-game, polkadots). A cart already at 60 shows nothing.
- Listen: an SNDH (any YM screen), a POKEY/SAP tune (fuji_hobbytronic), an MP3 (badapple): the pitch and
  tempo must not change between the two bits (they are in the bitstream's rates).
- Time, independently of the firmware: badapple's film must stay with its MP3 to the end (hostMicros vs
  the audio clock), and a stopwatch against sysinfo's uptime/bench page; sysinfo's frequency line only
  reads back the firmware's own N (111.1 or 100).
- Glass: Shift+F11's budget line should show the same cart's share ~10 % lower on the 111 bit.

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

### ZM-X v3: four RGB565 ops (R85 improvement 7a, docs/project/DECISIONS.md 2026-11-29)

True colour as a drawing format: a 32-bit word is two RGB565 pixels, and each op works on the six channel lanes
(R5 G6 B5, twice; no carry crosses a channel). `add565s` (saturating add: glows, light), `sub565s` (saturating
subtract: shadows), `avg565` (floor average, as avg8: blur and trails decay to black), `scale565` (each channel times
`(s + 1) / 256`, s = rs2's low byte: 255 keeps the picture, 0 is black: fades, modulate). funct7 12..15, funct3 0, in
`ZmX3Plugin`, written from MEMORY (`libs/zig/zmx3.zig` is the spec, `cycles/zmx_twin.h` zmx_565 the C twin, rom.wasm
`zmAdd565s` ... the browser's, system table 1.30). Measured on a Zmx23 core (`tests/test_zmx3_bench.py`, 320x200,
read wait 32), against the best rv32im SWAR on aligned words:

| loop | plain rv32 | ZM-X v3 | gain |
|---|---:|---:|---:|
| radial blur pass (zoomed fetch + average) | 15.80 c/px | 13.75 c/px | x1.15 |
| additive glow (picture + glow buffer) | 19.36 c/px | 11.70 c/px | x1.66 |
| fade (scale by 170) | 15.37 c/px | 7.48 c/px | x2.05 |

The blur is bound by its zoomed fetch (two u16 loads and a pack a word); the 565 floor average is only 5 SWAR ops,
so avg565 saves little there and stays for its LUT price (a trail or cross-fade loop without a zoom gains more).
The glow and the fade are bound by the line misses of their streams once the op is one instruction. A card image
uses the ops when its core's name says `Zmx23` (boards.mk BOARD_ZMX3 -> split.mk ZM_ZMX3); bmain prints `ZM ZMX3 0/1`.

### Out of context (Vivado 2026.1, xc7z020, the core alone, placed and routed at 10 ns)

| core | LUT | FF | RAMB36 | DSP | WNS |
|---|---:|---:|---:|---:|---:|
| I16w2D16w2SealFpuZmxE (today's) | 4,123 | 3,237 | 12.5 | 6 | +0.477 |
| I16w2D32w2SealFpuZmxE | 4,173 | 3,238 | 16.5 | 6 | +0.736 |
| I16w2D32w4SealFpuZmxE | 4,199 | 3,247 | 17.5 | 6 | +0.569 |
| I16w2D64w4SealFpuZmxE | 4,239 | 3,248 | 25.5 | 6 | +0.312 |
| I16w2D16w2SealFpuZmx2E (v2) | 4,317 | 3,279 | 12.5 | 6 | +0.655 |
| I16w2D32w4SealFpuZmx2E (both) | 4,396 | 3,281 | 17.5 | 6 | +0.427 |
| I16w2D32w4SealFpuZmx23E (+ ZM-X v3, 29 Nov) | 4,793 (+397) | 3,355 | 17.5 | 6 | +0.295 |
| I16w2D32w4SealFpuZmx2E at 9 ns (111.1 MHz) | 4,403 | 3,337 | 17.5 | 6 | +0.585 |
| I16w2D32w4SealFpuZmx23E at 9 ns (111.1 MHz) | 4,808 (+405) | 3,331 | 17.5 | 6 | +0.139 |

ZM-X v3's six channel multipliers went to LUTs (0 DSP more). Neither v3 run's worst path goes through ZmX3Plugin: at
10 ns it is decode->execute RS2 into the D$'s collision check (RS2 now also feeds v3's lanes), at 9 ns the I$ fetch
into the FPU scoreboard, the path the 111.1 MHz SoC builds already name. The v2 baseline run reproduced the table's
row above to the LUT. One seed each; the SoC bit decides.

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

## f64 on ZIGGY and BARD's FPU (R85 improvement 5, 28 Nov)

Branch `feat/peregrine-f64`: ZIGGY with RV32D (vexgen `double`, a 64-bit D$ behind a 32-bit Wishbone), the
`ziggy_f64` capability bit, RAYTRACE's key 6, BARD with the f32 FPU and a 32 KB D$. The cores, cycles, ABI,
Vivado table and board plan: docs/hardware/boards/PEREGRINE_F64.md.

## A cheaper FRESCO plane (R85 improvement 4, 28 Nov 2026, branch feat/peregrine-fresco)

**Where a plane's time went.** Line-major groups (`hold`/`keep`/`nopfb`) already keep a line on chip
between planes, so the brief's first candidate (row accumulation in BRAM) is spent: on union_main
(three overscan planes, one group) the row I/O left is one picture store a line. What a grouped plane
line costs is its fetch, then paint (~412 comp clocks), then mix (~406), back to back; and every line of
a fused-clear frame first paints the CLEAR colour (403). Keeping plane-major stacks on chip instead is
out of reach anyway: PFB + picture are ~1.8 MB against ~430 KB of free BRAM.

**What changed** (`rtl/video/zm_video_comp.v` `OVERLAP`, `SocParams.fresco_overlap`, `--fresco-overlap`;
0 on KESTREL, whose logic it leaves as it was): bit 0 runs the mix behind the paint in the same pass
(the mixer reads a pair only once the painter's `front` has passed it), so a plane line costs about
max(paint, mix); bit 1 makes the CLEAR fill lazy (a generation tag per line-buffer half, one RAMB18; a
real fill every 255th line). Pixels are unchanged: `tests/test_rtl_video_overlap.py` replays the whole
corpus on an OVERLAP 3 build against the machine and the browser's picture, with seven break tests.

**Predicted saving: compositor busy time.** RTL replay, `tools/video_phase.py <cart> <frame> --timing 24
--fuse --line-major --nopfb --overlap 0|3`, sys = comp x 111.1/125 (x 100/125). The overlap is of compute
phases, so the board's longer fetch latency leaves it as is. Calibration: replicants at OVERLAP 0 costs
(fetch + paint + mix) / 3 = 193 K comp a normal plane a frame; the board's `fr.*` measured 199.8 K and 202.5 K.

| enabled planes (all one group, fused clear) | normal (320 col, 200 lines): sys Mc at 111.1 (100) | overscan / fullscreen (280 lines) |
|---|---:|---:|
| each plane | -0.058 (-0.052) | -0.101 (-0.091) |
| 1 / 2 / 3 / 4 planes, with the fill (-0.100) | -0.16 / -0.22 / -0.27 / -0.33 | -0.20 / -0.30 / -0.40 / -0.50 |

| `fr.*` bench, board 111.1, comp clocks | today | predicted |
|---|---:|---:|
| fr.dirty.p1.comp / p2.comp | 453,453 / 655,976 | ~276,000 / ~414,000 |
| fr.static.p3.comp / p4.comp (every line composited) | 858,331 / 1,058,142 | ~551,000 / ~686,000 |

| cart, frame (recorded from this branch's carts) | planes | comp clocks a frame, 0 -> 3 | sys Mc at 111.1 |
|---|---|---|---:|
| union_intro 1300 (union's main screen) | 2 overscan | 730,153 -> 395,235 | -0.30 |
| replicants 300 | 3 normal | 810,791 -> 504,313 | -0.27 |
| union_l16 300 | 1 | 479,653 -> 256,455 | -0.20 |
| replicants_emlyn 300 | 1 | 478,892 -> 274,598 | -0.18 |
| leonard 300 | 1 | 422,165 -> 245,687 | -0.16 |
| tcb_colorshock 300 | 1, ~105 copper palette words a line | 483,640 -> 360,993 | -0.11 |
| union_main 300 (an old recording: the cart is gone) | 3 overscan | 981,037 -> 534,399 | -0.40 |

tcb_colorshock gains least: the CLEAR fill used to hide its copper list's palette writes (3 clocks a word,
before the paint). **The tables are compositor time, a ceiling for the frame:** the CPU's next HBL handler
and bookkeeping ran after `painted`, under the mix, and a kept pass now ends ~20 clocks after `painted`.
Measured with the firmware in the loop (`tools/video_sim_run.py <cart> --frames 4 --every 2 --soc
build/soc_video[_ovl3]`, sys 160 / comp 200 MHz, frame 1): tutorial (no handler) comp -174 K clocks, the
sequencer's frame -140 K sys, all of it; badflicker (a flicker handler every line) comp -209 K, frame
-120 K sys, 72 % of it. Both RTLs hash as scene_hash and the native host. A plane-major stack (a plane with an impure handler,
e.g. mpp_truecolor's) keeps its row loads and stores and saves the mix per plane, the fill once.

**Vivado** (one seed, 2026.1, `fit`, `--board peregrine --release --sys-mhz 111.111111111`):

| SoC at 111.1 | WNS sys | WNS comp | WHS | LUT placed | FF | Slices | BRAM tiles | DSP | .bit md5 |
|---|---|---|---|---|---|---|---|---|---|
| today (`PEREGRINE_SYS111`, the table above) | +0.111 | +0.581 | +0.033 | 16,105 | 16,226 | 6,656 | 45 | 72 | 92d584f4... |
| OVERLAP 3 (`PEREGRINE_FRESCO_SYS111`) | **+0.177** | +0.529 | +0.021 | 16,158 | 16,226 | 6,695 | 45.5 | 72 | d89a1af3... |

Every constraint met (TNS 0, THS 0); the worst sys path is still the audio PCM's (not FRESCO), so the
+0.066 ns is seed noise, and the build is under the +0.2 ns bar exactly as today's. The compositor alone
(OOC, 8 ns, placed): OVERLAP 0 = the base to the LUT (2,432 LUT, 4.5 tiles, 16 DSP, +0.604 ns), OVERLAP 3
+81 LUT, +64 FF, +1 RAMB18, 0 DSP, +0.661 ns (its worst path: the tag RAM into the mixer's DSP). With
improvement 3 (+5 RAMB36) the two stack to ~50.5 tiles. The 100 MHz build was not run. The .bit and its
reports: `prototypes/peregrine_day1/fresco/` (local, MD5SUMS).

**Board plan.** Build images and glass as for the 111.1 bit (the sys-clock plan above), boot the two 111.1
bits on the same card: `zigmachine_111mhz_fit.bit` (today) and the OVERLAP 3 one. Then: the ZIGGY bench's
`fr.*` page (SHOT0038/39 today; the `.comp` rows should drop as in the table, the frame `sys` rows by the
same amount once FRESCO is the limit), and OSD fps / `fpga/tools/board_fps.py --only` on union_main,
supplex_fs2, replicants_emlyn, tcb_colorshock, union_l16 and mpp_truecolor (the plane-major control),
against today's 111.1 numbers. Look at pictures too: a stale tag or a mixer ahead of the painter shows
as the CLEAR colour or the previous plane's pixels in a column band (the replay rules both out, the
board has never run it). `vcal.c`'s boot split of row costs assumes a FILL pass paints: on an OVERLAP 3
bit its `fill` figure reads the lazy fill (diagnostics only; the dirty-line planner times itself).

**Board result (28 Nov, bit d89a1af3):** the `fr.*` `.comp` rows landed within 1 % of the table
(p1 272,623, p2 414,133, p3 550,881, p4 687,630); replicants_emlyn Z mode 30 -> 60 fps. One regression,
in the firmware, not the RTL: fr.static.p0 (no plane) 106 K -> 403 K sys. A full composite of one plane
now beats comparing it (static.p1 410 K -> 300 K sys), so vadapt.h went OFF, and its 120-frame OFF hold
then composited every line of the no-plane frames that follow. Fix: a frame with no plane is planned
without vadapt (`vd_untimed`, cycles/vdirty.h; tests/test_vdirty.py, break test VD_BREAK=NOPLANE). It needs
a new system image, not a new bit.

## First-class true colour, part 7a (R85 improvement 7, 29 Nov 2026, branch feat/peregrine-tc7a)

Matt, 29 Nov: "tc will become the first class citizen for 3d demos". 7a is the two cheapest items: FRESCO's blend
modes with a true-colour key (R1, HW 1.22.0, docs/hardware/HW_API.md "Blend modes", DECISIONS 2026-11-29) and
ZM-X v3's RGB565 ops (above, "ZM-X v3"). 7b is CHISEL writing RGB565.

**Blend modes**: a plane mixes ALPHA (the 1.21.0 picture), ADD, SUB or MUL (modulate) over the planes below,
per line, and a keyed true-colour plane leaves one RGB565 value (TC_KEY, before the fade) transparent. The
machine's mixer (machine/video_blend.zig) is the spec; FRESCO's `zm_video_comp` BLEND computes the same bytes
(fpga/tests/test_rtl_video_blend.py: the whole corpus + s:blend, plane-major and line-major, on the wire, 16
mutants). Out of context on the 7020, placed at 8 ns (the comp clock), OVERLAP 3: 2,513 LUT / 2,224 FF /
5 BRAM / 16 DSP / +0.661 ns without, 2,785 / 2,482 / 5 / 16 / +0.458 with (+272 LUT, 0 DSP: MUL reuses the
second multiplier). KESTREL: the generated gateware (.v .xdc .tcl csr.json) and the synthesised compositor
netlist (OOC, 7010, attributes aside) are identical to origin/main's.

**The 7a bit** (`PEREGRINE_ALL_7A_SYS111` = PEREGRINE_ALL_SYS111 + the Zmx23 ZIGGY + `fresco_blend`, 111.1 MHz,
`fit`, Vivado 2026.1, one seed; prototypes/peregrine_day1/tc7a/, local):

| bit | sys WNS / WHS | comp WNS | pix / pix5x WNS | LUT | FF | slices | BRAM tiles | DSP | .bit md5 |
|---|---|---|---|---:|---:|---:|---:|---:|---|
| A PEREGRINE_ALL_SYS111 (set A) | +0.041 / +0.016 | +0.296 | +1.209 / +0.775 | 19,106 | 18,760 | 7,854 | 56 | 79 | 2ed2f3a7 |
| 7a PEREGRINE_ALL_7A_SYS111 | +0.040 / +0.018 | +0.298 | +1.200 / +0.327 | 19,571 (+465) | 18,934 | 7,935 (59.7 %) | 56 | 85 (+6) | 4536a088 |

Every constraint is met; sys is below the +0.2 ns bar as set A was, and its worst path is set A's audio mix
(`zm_audio_soc/u_core/u_mix/ym_p_reg` -> `out_l_reg`), not a 7a path. The +6 DSP are ZIGGY's (12 against the
v2 core's 6: in the SoC's synthesis v3's six scale565 multipliers went to DSPs, in the core's OOC to LUTs).

**Board plan** (the lead installs; no step needs JTAG): the bit, a system image of this branch (table 1.30:
`make build/hcycles/split/board_snd_fpu/sys.bin ZM_AUDIO=snd ZM_FPU=1 SND_FPU=1` with `BOARD=peregrine` and the
Zmx23 core named), the carts built `split-cart ZM_AUDIO=snd ZM_FPU=1 ZM_ZMX=1 ZM_ZMX2=1 ZM_ZMX3=1`. Boot prints
`ZM ZMX3 1`; the capability word has bit 10 (fresco_blend) only on this bit (bcaps.c's probe). PLANES LAB
(cart 170): keys e t y j cycle plane 0..3's mode, k the true-colour key; compare with the browser's picture.

### The combined bit: f64 at 111.1 MHz and 7a (29 Nov, branch integ/peregrine-combined)

`PEREGRINE_ALL_F64_TC7A_SYS111` = PEREGRINE_ALL_F64_SYS111 (docs/hardware/boards/PEREGRINE_F64.md "CHISEL TRI_PRE") with
one ZIGGY holding both RV32D and ZM-X v3, `I16w2D32w4SealFpuDZmx23EPRF` (`make vexgen-peregrine-f64-zmx3`: EPRF's flags
+ `zmx3`), and `fresco_blend`. The merge regenerates EPRF, Zmx23E and the BARD cores byte for byte against both branches.
`fresco_blend` travels in soc/zm_z7.py BoardOpts, so KESTREL's release elaborates as on origin/main (csr.json, .xdc,
.tcl identical; platform_z7.v differs in LiteX's date and the clock tree comment's order only). The CSR map is set C's
and the 7a bit's (one csr.json for all three).

| bit | sys WNS / WHS | comp WNS | pix / pix5x WNS | LUT | FF | slices | BRAM tiles | DSP | .bit md5 |
|---|---|---|---|---:|---:|---:|---:|---:|---|
| PEREGRINE_ALL_F64_TC7A_SYS111 (`perf`, one seed) | +0.255 / +0.024 | +0.326 | +1.209 / +1.245 | 23,809 | 21,016 | 8,774 (66.0 %) | 59 | 85 | 6c92f7f0 |

Every constraint is met, above the +0.2 ns bar on this placement (the f64 set moves ~0.2 ns between placements). Worst
sys paths: CHORUS's PCM wrap (`u_pcm/c` -> `st` CE, 10 levels, +0.255), FpuCore's add -> `merge_discardPre`
(12 levels, +0.319), ZM-X v3's result (`RS2` -> `execute_to_memory_ZMX3_RESULT`, 10 levels, +0.353), BARD's decode
(+0.368, 77 % route).

**Board plan**: the system image `make build/hcycles/split/board_snd_fpud/sys.bin ZM_AUDIO=snd ZM_FPU=2 SND_FPU=1`
(table 1.30), carts `split-cart ZM_AUDIO=snd ZM_FPU=2 ZM_ZMX=1 ZM_ZMX2=1 ZM_ZMX3=1`. Boot prints `ZM ZMX3 1`,
`ZM BLEND 1` and `ZM F64 1`; the capability word has bits 7, 8 and 10. Then the 7a plan (PLANES LAB e t y j / k, OBJ's
radial blur) and the f64 plan (RAYTRACE key 6, bench f64.div) on the one bit.
