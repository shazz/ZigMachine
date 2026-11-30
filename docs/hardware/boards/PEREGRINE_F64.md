# PEREGRINE: f64 on ZIGGY, and BARD's FPU (R85 improvement 5, 28 Nov 2026)

Branch `feat/peregrine-f64` (on improvement 3's `feat/peregrine-ziggy`). PEREGRINE only: KESTREL's two cores
regenerate byte for byte and its images are unchanged. Netlists: `make -C fpga vexgen-peregrine-f64`.

**29 Nov: f64 closes at 111.1 MHz** with the EPRF core (section "111.1 MHz" below, which supersedes every
"100 MHz only" in the sections written the day before; they are kept as the record of improvement 5).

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

## 111.1 MHz (29 Nov 2026, branch `perf/peregrine-f64-111`)

f64 now closes at the card's 111.1 MHz, and f32 divides and square roots cost what they do on the f32 core.
Netlists: `make -C fpga vexgen-peregrine-f64` (ZIGGY `...FpuDZmx2EPRF`, BARD `SndNdD16Dyn8SxFpu`); presets
`PEREGRINE_F64_SYS111` / `PEREGRINE_ALL_F64_SYS111` (soc/board_soc.py). Bits and reports:
prototypes/peregrine_day1/f64_111/ (local).

**The diagnosis** (`tools/vivado_ooc.sh INV=0.8` + `tools/timing_families.py`: endpoints grouped by family).
The EPR core out of context at 9 ns: -0.315 ns, 315 endpoints under +0.8 in 34 families. Four families were
logic, all four in or beside FpuCore; the rest (the D$'s hit -> stall/redo -> everything, the fetched word ->
register file) are 75-85 % route and moved with the flow, not with RTL:

| family (EPR, out of context, 9 ns) | slack | levels | what it was |
|---|---:|---:|---|
| multiplier sum -> roundpipe's shift count | -0.315 | 19 | norm's exponent +1, the underflow compare and the bias subtract, then the merge's mux, then the count's subtract |
| adder pre-shifter -> shifter | -0.097 | 15 | a 12-bit subtract and a negate in front of the 56-bit barrel shift |
| D$ way hits -> register file (49 endpoints) | +0.020 | 8 | the 4-way x 64-bit way mux in WRITEBACK, 81 % route (36 RAMB18 apart) |
| roundBack -> writeback (93 endpoints) | +0.079 | 21 | the overflow/underflow compares behind the 64-bit rounding adder |
| fetched word -> register file | +0.219 | 10 | the CPU's own, 77 % route |

And in the SoC, the `fit` directives themselves: area synthesis (AreaOptimized_high, ExploreArea) and a placer
that SPREADS logic (AltSpreadLogic_high) are what fits the 7010 at 100 % slices; on a 7020 at ~40 % LUT they
only cost timing (the 111.1 builds' worst paths were 76-84 % route).

**The fixes**, all on vexgen flags (`fpga/vexgen/patches/fpucore_timing111.patch`, default off, edits on
existing lines: every other core regenerates byte for byte). None costs a cycle:

| flag | what | out of context at 9 ns after it |
|---|---|---:|
| (EPR) | | -0.315 |
| `dmux` | DataCacheConfig.earlyDataMux: the way mux in MEMORY, registered | |
| `addpipe` | the adder's shift count picked from two registered differences (rs2-rs1, rs1-rs2) by the sign; "the sum is zero" registered with the leading-one count | |
| `mulpipe` | the multiplier's exponent forms for both normalisation outcomes registered beside the sum; norm selects | |
| `backpipe` | the overflow/underflow compares for exp and exp+1 registered by roundFront; roundBack picks by the carry | +0.167 (the four together) |
| `mergepipe` | roundpipe's shift count per merge input, selected by the grant | +0.165 (the next family: the CPU's fetch) |
| `singlefast` | a single-precision fdiv/fsqrt stops the 53-bit unit at the f32 unit's step (14 of 28, 25 of 54) | +0.161 |
| `divdirect` | roundpipe's register on the divider's/root's result out again; the divider's exponent forms registered while it iterates | +0.461 |
| (addpipe's zero flag, after SoC run s2) | | **+0.311** (its limit is now route: the FPU's load commit, 77 %) |

EPRF = EPR + all seven: 6,741 LUT (+412), 5,082 FF, 27 BRAM tiles, 13 DSP. Out of context the same netlist moves
~0.15 ns from run to run once its limit is a routed family (the last three rows are one such band).

**Cycles** (`tests/f64/bench.c` and rtbench; the f32 core is improvement 3's). The first three rows are ONE
rv32imf image (`-DBENCH_F32`, `rtbench/run.sh <core> f`) on the three cores; the last three the rv32imfd builds:

| | f32 core | EPR | EPRF |
|---|---:|---:|---:|
| f32 add / mul (the same image) | 9.0 / 10.0 | 9.0 / 10.0 | 9.0 / 10.0 |
| f32 div / sqrt (the same image) | 21.0 / 31.9 | 35.9 / 61.9 | **21.0 / 31.9** |
| RAYTRACE's tracer, the same image: Q16.16 / f32 / soft f64 | 19,976 / 6,051 / 220,695 | 19,976 / 8,095 / 220,695 | 19,976 / **6,095** / 220,711 |
| f64 add / mul | | 9.0 / 10.0 | 9.0 / 10.0 |
| f64 div / sqrt | | 35.9 / 61.9 | 34.9 / 60.9 |
| the tracer built ilp32d: Q16.16 / f32 / f64 | | 19,974 / 8,132 / 8,147 | 19,974 / 6,132 / 8,092 |

The integer path (Q16.16) is unchanged to the cycle: no pipeline stage was added to the CPU. The board's f32
loss on the f64 bit (RAYTRACE key 2: 7,009 px/s where the f32 core gives ~8,300 at 100 MHz) was the divider and
the root; EPRF's f32 tracer is 0.7 % above the f32 core's on the same image (EPR: +34 %). f64 itself stays what it was (ilp32f calls, loads
through the stack: "Follow-ups").

**CHORUS** (`--audio-pipe`, zm_audio_soc PIPE = 1, default 0 = KESTREL's): the PCM volume product registered (one
more clock a channel) and the mix's sums registered before the clamp (one more clock a sample); same samples.

**BARD** (Matt, 29 Nov: the 32 KiB D$ gained nothing on the board on any format, and the 3D pipeline wants the
BRAM): `SndNdD16Dyn8SxFpu`, KESTREL's BARD + the f32 FPU.

| BARD, out of context at 9 ns | LUT | FF | BRAM tiles | DSP | WNS |
|---|---:|---:|---:|---:|---:|
| SndNdD16Dyn8Sx (KESTREL's) | 1,721 | 1,240 | 12 | 4 | +0.363 |
| SndNdD32Dyn8SxFpu | 3,653 | 3,096 | 17.5 | 6 | +0.233 |
| **SndNdD16Dyn8SxFpu** | 3,665 | 3,096 | 13.5 | 6 | +0.558 |
| SndNdD16Dyn8SxFpu + `fpupipe` | 3,660 | 3,125 | 13.5 | 6 | +0.371 (no gain: not kept) |

The 16 KiB D$ gives 4 BRAM tiles back and is better out of context, but it shortened no sys path in the SoC:
BARD's worst family (its fetched word / writeback -> I$ and register file, 74-84 % route) was at +0.238 with the
32 KiB core (s1) and at +0.193 / +0.232 with the 16 KiB one (s2 / s5).

**The SoC at 111.1 MHz** (FRESCO OVERLAP 3 + CHISEL POLY + CHORUS PIPE in every row; `perf` =
PerformanceOptimized synthesis, Explore opt, ExtraTimingOpt placer, AggressiveExplore route and phys_opt):

| build | ZIGGY | BARD | flow | LUT | slices | BRAM tiles | DSP | sys WNS / WHS | comp WNS | sys limited by |
|---|---|---|---|---:|---:|---:|---:|---|---|---|
| lead's set A (no f64, no PIPE) | D32w4 + ZM-X v2 (f32) | SndNdD32Dyn8SxFpu | fit | | | | | +0.041 | | CHISEL |
| s3: the same set under `perf` | D32w4 + ZM-X v2 (f32) | SndNdD16Dyn8SxFpu | perf | 20,397 | 7,708 | 49.5 | 78 | +0.039 / +0.016 | +0.444 | CHISEL's triangle walker (st3/t -> y, 13 levels, 66 % route) |
| s1 | EPR + dmux,addpipe,mulpipe,backpipe,mergepipe | SndNdD32Dyn8SxFpu | perf | 22,755 | 8,389 | 63 | 85 | **+0.222** / +0.034 | +0.403 | CHISEL (st3/y -> pxu), then BARD's fetch |
| s2 | EPRF before the adder's zero flag | SndNdD16Dyn8SxFpu | perf | 22,879 | 8,488 | 59 | 85 | +0.175 / +0.012 | +0.360 | FpuCore: the adder's zero compare -> shift count (fixed below) |
| **s5: PEREGRINE_ALL_F64_SYS111** | **EPRF** | **SndNdD16Dyn8SxFpu** | perf | 22,944 | 8,464 | 59 | 85 | **+0.232** / +0.023 | +0.273 | BARD's fetched word -> register file (78 % route); ZIGGY's first family is at +0.308 |

What this says, plainly:
- **f64 at 111.1 MHz reaches the +0.2 ns bar** (s5: +0.232; s1: +0.222 with the 32 KiB BARD), with the f32
  divide and root at the f32 core's cycles, and no cycle added anywhere. 43 % LUT, 59 BRAM tiles (the lead's
  100 MHz f64 set: 65), 85 DSP.
- **The margin is thin and not ZIGGY's.** In s5 the f64 core's own paths start at +0.308; what sits at the bar
  is route: BARD's and ZIGGY's stall chains, and CHISEL's triangle walker (zm_blit_tri: the step enable through
  zm_blit_twalk's carry into the FSM, 13 levels), which moved between +0.039 and +0.42 from one run to the next
  and is what held the no-f64 set at +0.039 (s3) and +0.041 (set A). Run to run the same RTL moves ~0.2 ns on
  those families: s5's +0.232 is a result at the bar, not a margin over it. A register in CHISEL's triangle
  step (behind a parameter, with its pixel-exact tests) is the next thing that buys margin for EVERY 111.1 set.
- **`perf` against `fit` is not separated by these runs.** The f32 set came in the same under both (s3 +0.039,
  set A +0.041, each on CHISEL), which suggests the directives are not what closed f64; the control that would settle it (the EPR core
  under `perf` with PIPE and the 16 KiB BARD) was queued and NOT run (the box's gate lock was held for the
  rest of the session). Out of context, at the same settings, EPR is -0.315 and EPRF +0.311.
- **What f64 costs at 111.1** (s5 against s3, the same flow): +2,547 LUT, +9.5 BRAM tiles, +7 DSP, and a sys clock
  that sits at the bar. What it gives is unchanged from improvement 5: f64 add/mul/div at 9/10/35 cycles where soft
  float takes 143/273/558, but a cart's f64 still pays the ilp32f calls and the loads through the stack
  (RAYTRACE key 6 was 4,856 px/s against key 2's 7,009 on the 100 MHz bit); that is cart/ABI work, not timing.
- **Not tried, and why:** a 32-bit D$ with two-beat f64 loads, and ZIGGY's D$ at 16 KiB 2-way: `dmux` took the
  64-bit load path out of the list (its first family is at +0.5 out of context), so neither was needed for timing
  (D16w2 would still return 9 BRAM tiles); VexRiscv plugin options that cost IPC (hazard / bypass / branch
  stage): no cycle had to be given up; a pblock for ZIGGY: the remaining families are stall chains that cross
  the core, the caches' BRAM columns and the FPU, which a box does not shorten.


Every constraint met in every row (TNS 0, THS 0).

**Tests.** `tests/test_f64.py` on EPR and EPRF: the 34,000 vectors, the three-way hash, the bus shape, interrupts;
new: `tests/f64/mix.c` (ops in flight together: a divide and a root with single and double adds and multiplies
behind them at 80 alignments, against one at a time; the vectors never had two results in the merge the same
clock) and `tests/f64/single.c` (20,120 fdiv.s/fsqrt.s pairs, five rounding modes, results and fflags: the D
core's hash is the f32 core's). ZM_RTL_BREAK=1: vexgen `brk=` add_exp12, mul_exp1, back_carry, merge_grant,
single_early, div_pre, add_zero put a wrong value in each new register; each fails. test_bcaps, test_zmx2,
test_blit_dcache (on EPRF) and test_rtl_audio (three PIPE benches, three PIPE mutants) pass with their break
tests. `dmux` is VexRiscv's own DataCache option: no mutant of ours, the suites above run on it. KESTREL: its
two cores regenerate byte for byte with the patch in place, and its elaborated release SoC (csr.json, .xdc,
platform_z7.v apart from LiteX's date and comment order) is unchanged. rtl/audio is KESTREL's too: with PIPE = 0
the new registers have no reader and state 9 does what the default arm did; its 7010 synthesis was not re-run.
NOT RUN: the board SoC sim of this set (`tools/hp_sim_split.py tutorial --f64`, now EPRF + SndNdD16Dyn8SxFpu +
PIPE on build/soc_hp_snd_f64f): EPRF and PIPE = 1 are proven in their own testbenches, not yet together in the SoC.

**Board plan (111.1).** Bitstream `zigmachine_s5_all_f64_111_eprf_bardD16fpu_perf.bit`, a system image built
`make board-split ZM_FPU=2 SND_FPU=1 ZM_AUDIO=snd` for 111.1 MHz. Expect: `ZM F64 1`; bench f32.div / f32.sqrt
~21 / 32 cycles (36 / 62 on the 100 MHz f64 bit), f64.div ~35; RAYTRACE key 2 back to the f32 core's cycles a
pixel (~9,200 px/s at 111.1, as set A), key 6 ~11 % above set B's 4,856 px/s from the clock alone; BARD % as bit A.

### CHISEL TRI_PRE: the triangle walker's step registered (29 Nov, later the same day)

What held every 111.1 set was TRIANGLE's edge walk: hidden rows != 0 -> the walker's `sa` -> its operand mux ->
the 18-bit add -> `carry` -> zm_blit_tri's state machine (st3/t -> y, 13 levels). `zm_blit TRI_PRE = 1`
(`--chisel-tri-pre`, SocParams.chisel_tri_pre, default 0 = KESTREL's): zm_blit_twalk registers "the next sb
moves x", a function of e, dy and the sign, loaded each clock from their NEXT values (e cleared, moved or held,
each on its own adder beside e's), and zm_blit_tri keeps "t != 0" in a register beside t. The carry is the same
on every clock for any inputs, so a triangle takes **the same clocks** as well as the same pixels: the speed
script and 3,000 random triangles are clock for clock equal to TRI_PRE = 0 (tests/test_rtl_blitter.py), every
script is pixel-exact on a TRI_PRE build, three mutants fail, and the TRIANGLE and POLY tests and mutants pass
unchanged (POLY has its own walker, zm_blit_tpoly: TRI_PRE does not reach it). +104 LUT.
CHISEL (POLY = 1) out of context at 9 ns: the st3 families were its first three (+0.393 .. +0.515); with TRI_PRE
none is under +1.2, and its limit is POLY's own setup (g_poly.tp/g py -> ax/bx, 13-14 levels, +0.28 .. +0.55).

The SoC at 111.1 MHz with it (FRESCO OVERLAP 3 + POLY + PIPE + TRI_PRE, BARD SndNdD16Dyn8SxFpu, `perf`; every
constraint met in every row). Each set was built TWICE from the same logic: the second build's only difference
is the names of the HP ports' signals (soc/zm_z7.py BoardOpts, below), which is a different placement:

| build | ZIGGY | sys WNS | comp WNS | sys limited by |
|---|---|---:|---:|---|
| s6: PEREGRINE_ALL_SYS111_PERF | improvement 3 (f32) | **+0.354** | +0.658 | CHORUS's PCM wrap (c -> mem_addr, 12 levels), then the stall chains (+0.45) |
| s8: the same, rebuilt | improvement 3 (f32) | +0.127 | +0.427 | CHISEL's pixel queue -> its RAM (72 % route), ZIGGY's D$ -> register file (79 % route) |
| s7: PEREGRINE_ALL_F64_SYS111 | EPRF (f64) | **+0.387** | +0.401 | CHORUS's PCM wrap (12 levels), BARD (+0.41), POLY's setup (+0.47, 15 levels) |
| s9: the same, rebuilt | EPRF (f64) | +0.190 | +0.529 | BARD's and ZIGGY's writeback stall -> the I$'s BRAM enables (77-78 % route), FpuCore's divider -> shift count (+0.196, 11 levels) |

- **The triangle walker is out of the list** in all four (it was the worst sys path of set A, of s3, and second in
  s1): the no-f64 set moved from +0.039 / +0.041 to +0.354 / +0.127, the f64 set from +0.222 / +0.175 / +0.232 to
  +0.387 / +0.190.
- **The bar is still not held on every placement.** The same logic lands 0.2 ns apart (s6/s8, s7/s9). What is
  left at the bottom is route: the two CPUs' writeback-stall chains into the I$'s RAM enables and the register
  file, and CHISEL's pixel queue into its RAM. The logic families behind them: POLY's setup (zm_blit_tpoly's g:
  py/qy -> ax/bx, 13-15 levels), CHORUS's PCM wrap (channel RAM -> loop compare -> subtract -> address, 12
  levels), FpuCore's divider -> roundpipe's shift count (11 levels).
- A build that lands under +0.2 is a placement to redo (another directive, or the seed of a renamed signal),
  not a design miss; the board candidates are s7 (f64) and s6 (no f64).

**soc/zm_z7.py BoardOpts.** Two more parameters on `_board_soc` renamed every HP signal in KESTREL's elaborated
platform_z7.v: migen names a signal from the store that binds it, and a local slot past 15 is stored by another
opcode. The PEREGRINE options now travel in one argument (the slot `chisel_poly` had), and KESTREL's release
elaborates as on main again. s6 and s7 were built before that fix (commit "CHISEL TRI_PRE"), s8 and s9 after it.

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
- 111.1 MHz: done for f64, and CHISEL's triangle step is registered (TRI_PRE). Next, in order: POLY's setup
  (zm_blit_tpoly g), CHORUS's PCM wrap, FpuCore's divider -> shift count; the stall chains are route.
- The rest of ABI_RULES §5 (the board declares astro, chisel_v2, ziggy_fpu ... from the bitstream).
