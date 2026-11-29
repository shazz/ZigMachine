# PEREGRINE: f64 on ZIGGY, and BARD's FPU (R85 improvement 5, 28 Nov 2026)

Branch `feat/peregrine-f64` (on improvement 3's `feat/peregrine-ziggy`). PEREGRINE only: KESTREL's two cores
regenerate byte for byte and its images are unchanged. Netlists: `make -C fpga vexgen-peregrine-f64`.

## The core

- **RV32D needs a 64-bit D$.** `fld`/`fsd` move a register-file word through the D$, so vexgen `double`
  builds it 64 bits wide. Everything around ZIGGY is 32-bit Wishbone (posted stores, prefetch refills, the
  video snoop, the IO fence, ZMCycles), so `vexgen/src/main/scala/zm/ZmDBus64.scala` turns the 64-bit D$ bus
  back into the 32-bit one, beat for beat: the same 8-beat refill burst, one beat at its own word for a
  1/2/4-byte access (an IO register's neighbour is never read), two beats for `fld`/`fsd`.
- **`fpupipe`** (`ZmFpuPipe.scala`): a register on the CPU -> FpuCore command. Out of context the D core's
  worst path ran from the decoded instruction through the command into the scoreboard write (-1.31 ns at 9 ns).
  No cycle cost on a dependent chain. Build A's worst path (improvement 3's f32 ZIGGY, +0.009) is that same
  path, so `fpupipe` is a candidate for the f32 core too (improvement 3's own +0.121 path went through the
  commit stream instead).
- **`roundpipe`** (`vexgen/patches/fpucore_round_pipe.patch`, `FpuParameter.roundPipe`): FpuCore's rounding
  computes the subnormal shift count from the merged value before its input register (the f64 exponent
  subtract + compare headed an 18-level, 10.5 ns path), and the divider's and square root's results are
  registered into the merge (+1 cycle on those two). gen.sh builds a patched COPY of the pinned VexRiscv
  (`build/vexgen_src/`); the patch's edits sit on existing lines, so every core without it is the same netlist.
  The release candidate is `I16w2D32w4SealFpuDZmx2EPR` (improvement 3's D$ 32 KiB 4-way + ZM-X v2, + D, both).
- **Two VexRiscv deviations** (measured in f64 by tests/f64; FpuCore's code does the same for f32): the FMA is not fused (the product is rounded
  first, up to ~100 ulp after a cancellation: nothing emits it, `-ffp-contract=off` and wasm has no fma), and
  sign injection of a NaN keeps the NaN's sign (`-x`, `fabs` of a NaN).

## Cycles (core testbench, `tests/f64/bench.c`, a dependent chain, cycles an op)

| op | ZIGGY today (soft f64; f32 FPU) | the D core |
|---|---:|---:|
| f64 add / mul / div | 142.6 / 272.6 / 557.6 (board bench: 142.8 / 272.5 / 557.5) | **9.0 / 10.0 / 35.9** |
| f64 sqrt | (libm) | 61.9 |
| f64 floor / ceil / trunc / nearest (the system table's, `cycles/zm_mathd.c`) | picolibc soft-double | two fadd.d (~25, estimated) |
| f32 add / mul | 9.0 / 10.0 | 9.0 / 10.0 |
| f32 div / sqrt | 21.0 / 32.0 | **36.0 / 61.9** (the divider is sized for 53 bits: a regression for f32 carts) |
| a call passing and returning a double | | 75.1 (ilp32f, the image ABI) / 26.1 (ilp32d) |
| (the rows above: the release candidate ...FpuDZmx2EPR) | | |
| a wasm f64 load (zm_variant.h: two lw through the stack) + add | | 28.1 |

The ZIGGY bench's f64.* rows run `k_dadd/k_dmul/k_ddiv` on a ZM_FPU=2 image (`fpu=2` in its info line), so the
board should read ~9 / 10 / 36 cycles (R97: compare cycles, not the card's µs).

RAYTRACE's tracer, natively on the core (`tests/f64/rtbench/run.sh`, Zig straight to RV32, cycles a first-picture
sample): improvement 3's f32 core Q16.16 19,976 / f32 6,051 / soft f64 220,695; the RV32D core f32 8,095 (+34 %, the
divider and square root) / **f64 8,147**: mode 6 costs about what mode 2 does on the same core. The f64 leg is
built ilp32d (Zig's default with D); the cart's ilp32f pays ~49 cycles more for each double crossing a call, and its
f64 loads go through the stack (~19), so the cart's mode 6 lands above mode 2 by an unmeasured margin.

## The ABI (docs/project/DECISIONS.md 2026-11-28 "PEREGRINE's f64 ABI")

ZM_FPU=2 (`cycles/cycles.mk alignedd`): `-march=rv32imfd -mabi=ilp32f`, picolibc's rv32imf multilib. The calling
convention is KESTREL's, so KESTREL-built cart images bind a ZM_FPU=2 system and the reverse; a ZM_FPU=2 image
on a core without D prints `ZM F64 0` and stops (`trap.c zm_f64_check`), on PEREGRINE's D core `ZM F64 1`.
BARD: `make SND_FPU=1` builds its players `-march=rv32if_zmmul -mabi=ilp32` (F inside, the soft ABI outside, so
the rv32i multilib and the Zig jobs object are unchanged), into `build/hcycles/snd_fpu/`.

## The capability bit: `ziggy_f64` (bit 7)

machine/sdk/caps.zig, docs/hardware/ABI_RULES.md. The browser and native host set it; the board's firmware
declares it only from a ZM_FPU=2 image (`cycles/bcaps.c`, `bcaps_word.h`: tests/test_bcaps.py runs each image
flavour on the core, KESTREL's soft and FPU images read 0). RAYTRACE's key 6 (F64 FLOAT ON ZIGGY, keys 4/5 are
GfA Punch's) runs only with the bit; otherwise its name line says "6 NEEDS PEREGRINE'S F64 FPU".

## Tests

`fpga/tests/test_f64.py`: ~34,000 vectors (every D op, four rounding modes, edges and random bands) against
`tests/f64/f64_ref.c`, result bits and fflags; the soft-float / FPU / host three-way hash; a dependent
fld -> op -> fsd chain equal to the soft build's; the same with a timer interrupt every 97 cycles; the bus
shape against the f32 core. ZM_RTL_BREAK=1: a core without D, three broken reference rules, three bridge
mutants (vexgen `brk=`). `tests/test_bcaps.py`. Also on the D cores: test_zmx2, test_blit_dcache.
The board SoC sim (`tools/hp_sim_split.py tutorial --f64 --frames 6 --every 6`, build/soc_hp_snd_f64: the RV32D
ZIGGY + BARD's FPU, ZM_FPU=2 + SND_FPU=1 split images, 34 min under sim-b): boots with `ZM F64 1`, runs to the end,
no underrun, the hashes equal scene_hash.mjs's and the native host's. `make board-split ZM_FPU=2 SND_FPU=1
ZM_AUDIO=snd` builds the card's system image (build/hcycles/split/board_snd_fpud/sys.bin) and the shelf's carts.
`./build.sh --only raytrace`: all 10 harness jobs pass. The same ZM_FPU=2 image on a model with KESTREL's f32 ZIGGY
(I16w2D16w2SealFpuZmxE): `ZM ZMX 1`, `ZM ZMX2 1` (trap.c's twins), `ZM F64 0`, "this image is PEREGRINE's (RV32D) and
the core has no D", `ZM END 3`: the loud stop the ADR relies on. Neither sim ran cart f64 (tutorial has none) and
the bench cart was built, not run: the f64 arithmetic itself is the core testbench's (tests/test_f64.py).

## Out of context (xc7z020, the core alone, placed and routed)

| core | LUT | FF | BRAM tiles | DSP | WNS 9 ns (111.1) | WNS 10 ns |
|---|---:|---:|---:|---:|---:|---:|
| ZIGGY I16w2D32w4SealFpuZmx2E (improvement 3) | 4,403 | 3,337 | 17.5 | 6 | +0.585 | |
| ZIGGY ...FpuDZmx2E (D) | 6,395 | 4,943 | 27 | 13 | -1.308 | |
| ZIGGY ...FpuDZmx2EP (D, fpupipe) | 6,371 | 5,165 | 27 | 13 | -1.573 | -0.123 |
| ZIGGY ...FpuDZmx2EPR (D, fpupipe, roundpipe; first patch) | 6,384 | 5,055 | 27 | 13 | -0.726 | |
| ZIGGY ...FpuDZmx2EPR (the final patch) | 6,307 | 5,084 | 27 | 13 | | +0.390 |
| ZIGGY I16w2D16w2SealFpuDZmx2EPR (KESTREL's D$ geometry + D) | 6,259 | 5,074 | 18 | 13 | | +0.235 |
| BARD SndNdD16Dyn8Sx (KESTREL's) | 1,721 | 1,240 | 12 | 4 | +0.363 | |
| BARD SndNdD32Dyn8SxFpu (f32 FPU, D$ 32 KB) | 3,653 | 3,096 | 17.5 | 6 | +0.233 | |

The D core's BRAM: the 64-bit D$ maps to 36 RAMB18 (18 tiles, 8 at 32 bits). At 9 ns the EPR core still fails
in FpuCore (the divider's output into the merge, -0.73; the adder's shifter) and in the 64-bit D$'s load path
into the register file (-0.38): the CPU's own paths, so f64 is a 100 MHz core with the stock FpuCore.

## The SoC on the 7020 (Vivado 2026.1, `fit` unless noted; bits + reports: prototypes/peregrine_day1/f64/, local)

| build | ZIGGY | BARD | sys MHz | LUT placed | slices | BRAM tiles | DSP | sys WNS / WHS | comp WNS |
|---|---|---|---|---:|---:|---:|---:|---|---|
| improvement 3 (reference) | D32w4 + ZM-X v2 | SndNdD16Dyn8Sx | 100 | 16,041 | 6,463 | 50 | 72 | +0.548 / +0.024 | +0.522 |
| improvement 3 (reference) | D32w4 + ZM-X v2 | SndNdD16Dyn8Sx | 111.1 | 16,217 | 6,702 | 50 | 72 | +0.121 / +0.023 | +0.246 |
| A | D32w4 + ZM-X v2 | **SndNdD32Dyn8SxFpu** | 111.1 | 18,175 (+1,958) | 7,483 | 55.5 (+5.5) | 74 (+2) | +0.009 / +0.021 | +0.524 |
| B | **EPR (first roundpipe)** | SndNdD32Dyn8SxFpu | 100 | 20,066 | 8,046 | 65 | 81 | +0.048 / +0.020 | +0.490 |
| C | **EPR** | SndNdD32Dyn8SxFpu | 100 | 19,923 (+3,882) | 8,083 | 65 (+15) | 81 (+9) | **+0.090** / +0.020 | +0.430 |
| D | EPR, `fit_timing` | SndNdD32Dyn8SxFpu | 100 | 19,920 | 8,105 | 65 | 81 | +0.008 / +0.020 | +0.430 |

Every build met every constraint (TNS 0, THS 0); none reaches the +0.2 ns release bar. A's worst path is improvement 3's
own (I$ fetch -> FPU scoreboard target, +0.009; `fpupipe` cuts exactly this path in the D core), so BARD's FPU and
D$ 32 KB fit 111.1 MHz on timing as well as improvement 3 does. f64 does not close at 111.1 with the stock FpuCore:
out of context at 9 ns the EPR core still fails in FpuCore and in the 64-bit D$'s load path into the register file
(-0.38 ns, the CPU's own path). At 100 MHz C closes at +0.090: FPU short-pipe response -> fetch, then the multiplier's
sum -> roundpipe's shift count (+0.138); D (`fit_timing`) is worse (+0.008, the 64-bit D$ data -> register file).
ZIGGY's f64 alone is about C - A: +1,750 LUT, +9.5 BRAM tiles (the 64-bit D$ maps to 36 RAMB18; KESTREL's D$ geometry
with D takes 18 tiles instead of 27 out of context), +7 DSP. BRAM: ~45 + improvement 3's 5 + BARD 5.5 + f64 9.5 = 65 of
140, leaving 75 (the 3D pipeline wants ~80: take the D16w2 f64 core, -9, or skip BARD's D$ 32 KB).

## BARD with the f32 FPU and a 32 KB D$ (5b)

`SndNdD32Dyn8SxFpu` (vexgen `snd,nodiv,dynpred,h8,shex,fpu`, D$ 32 KiB 2-way): out of context +1,932 LUT, +5.5 tiles,
+2 DSP, +0.233 ns at 9 ns (KESTREL's BARD +0.363); in build A the SoC still meets 111.1. Its players: `make SND_FPU=1`
(F inside, soft ABI outside): the play image's f32 work becomes 118 FPU instructions where KESTREL's image calls
libgcc (`__mulsf3` x35, `__eqsf2` x26, `__gesf2` x22, `__divsf3` x16 ...: audioRender 38 calls, the mixer's f2151 40).
NOT MEASURED: `make snd-bench` does not link on this branch for either flavour (its image overflows BARD's 2 MiB
code region by 9,552 bytes with KESTREL's flags too; not checked on main). The board's OSD BARD %
is the measurement (board plan step 4).

## Board plan (for Matt: the lead uploads, the OSD is read)

1. Bitstream: `zigmachine_r85f64_C_f64epr2_bardfpu_100.bit` (100 MHz, +0.090 ns: below the bar, every constraint met)
   with a system image built `make board-split ZM_FPU=2 SND_FPU=1 ZM_AUDIO=snd` from this branch (BOARD left at
   kestrel: the CSR map is the same SoC's, and BOARD=peregrine's elaboration needs the 7020's openXC7 chipdb). The boot log must say
   `ZM F64 1` (and `ZM ZMX2 1`). Cart images: ZM_FPU=2 for f64 in hardware; KESTREL's ZM_FPU=1 images run as they are.
2. ZIGGY bench (`make native-cart NAME=bench ZM_FPU=2`, info `fpu=2`): f64.add / mul / div ~9 / 10 / 36 cycles
   (today 142.8 / 272.5 / 557.5), f32.div ~36 (today 21). Read in cycles (R97).
3. RAYTRACE: key 6 = F64 FLOAT ON ZIGGY (with a ZM_FPU=2 image; on KESTREL or a ZM_FPU=1 image the name line says it
   needs PEREGRINE's f64 FPU; a KESTREL-built ZM_FPU=1 cart image on a ZM_FPU=2 system reads the bit as 1 and runs
   key 6 at soft-float speed: the bit is the system image's). Expected: mode 6 about mode 2's cycles a pixel on the
   same bitstream or somewhat above (rtbench: 8,147 vs 8,095 a sample natively; the cart's ilp32f calls and stack
   loads come on top), and mode 2 ~25-35 % slower than on improvement 3's f32 core (the divider). With mode 2 on
   KESTREL's FPU at ~12,000 cycles a pixel, mode 6 ~16,000-22,000 cycles a pixel: ~4,500-6,000 px/s at 100 MHz (the HUD's px/s
   is tracing time; on a 111.1 MHz card read cycles or OSD time, not the cart's µs, R97). Today's f64 on ZIGGY
   (ASTRO soft side) is ~36x slower than f32.
4. BARD: the OSD's BARD % on wow_scroller (130 % of a core on KESTREL), an MP3 cart and a SID/SAP cart, this bit
   against improvement 3's 100 MHz bit: expect the YM/Paula render's f32 share to drop; the 68000 emulation only
   gains from the D$.
5. Regression: the carts of improvement 3's step 2 (ZIGGY ROTO 256 / VOXEL, RNO Natrium, racer's bench lap, sb_spike,
   polkadots, skystrike): f32 carts may lose a little to the slower fdiv/fsqrt; any other drop is a bug.

## Follow-ups

- A typed f64 load/store path in zm_variant.h (today two lw through the stack, ~19 cycles a wasm f64 load).
- f32 div/sqrt: FpuCore's iterative units are sized for 53 bits; a separate 24-bit unit would win back f32.div 21.
- 111.1 MHz: the 64-bit D$ load path and FpuCore's short-pipe response; `fpupipe` also for improvement 3's f32 core.
- The rest of ABI_RULES §5 (the board declares astro, chisel_v2, ziggy_fpu ... from the bitstream).
