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
