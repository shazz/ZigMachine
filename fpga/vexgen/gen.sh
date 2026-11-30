#!/usr/bin/env bash
# Generate VexRiscv netlists with other cache geometries (CYCLES.md "Memory path"),
# with the JDK + sbt that `ZM_VEXGEN=1 tools/setup.sh` puts in fpga/.tools/.
#
#   vexgen/gen.sh I16w2D4:16384:2:4096:1 [<name>:<i$ bytes>:<i$ ways>:<d$ bytes>:<d$ ways>[:seal] ...]
#
# A trailing `:<flags>`, comma-separated, adds options: `seal` builds the sealed
# core (rtl/seal/README.md: U-mode and the bus-window translator, which
# instantiates rtl/seal/zm_seal.v as a black box); `relaxpc` registers the PC
# before the I$ (fmax, fpga/README.md "Timing under openXC7"); `nopred` / `dynpred`
# replace the static branch prediction by none / a dynamic target predictor
# (`make -C fpga vexgen-board` makes the board core and its `nopred` twin); `h8` sets
# the dynamic predictor's BTB to 256 entries (TIMING_FABLE.md pass 3); `fpu` adds RV32F; `double` adds RV32F
# and RV32D (PEREGRINE only: a 64-bit D$ behind a 32-bit Wishbone, vexgen/src/main/scala/zm/ZmDBus64.scala);
# `fpupipe` registers the CPU -> FPU command (ZmFpuPipe.scala: the D core's timing); `roundpipe` sets
# FpuParameter.roundPipe (vexgen/patches/fpucore_round_pipe.patch: the f64 rounding's shift count a stage early);
# `dmux` registers the D$'s way mux in MEMORY (DataCacheConfig.earlyDataMux); `addpipe`, `mulpipe`, `backpipe`,
# `mergepipe`, `singlefast`, `divdirect` are vexgen/patches/fpucore_timing111.patch's FpuParameter options (the f64
# core at 111.1 MHz, docs/hardware/boards/PEREGRINE_F64.md "111.1 MHz": zero-latency cuts in FpuCore, and f32
# fdiv/fsqrt at the f32 core's cycles); `brk=<name>` builds a break-test mutant (tests/test_f64.py), never a release core;
# `snd` prefixes every module ZmSnd_ (the sound CPU next to the cart CPU in one SoC:
# docs/hardware/FPGA_SOUND_CPU.md), so the two netlists' VexRiscv/DataCache/InstructionCache never clash;
# `vu` prefixes them ZmVu_ (PEREGRINE's VU1, docs/hardware/studies/PEREGRINE_VU.md: a third core in the SoC);
# `nodiv` drops the divider (Zmmul: DIV/REM trap, so the firmware is built -march=rv32i_zmmul);
# `zmx` adds the ZM-X v1 custom ops (docs/hardware/studies/KESTREL_NEXT_ISA.md, ZmXPlugin + ZmMulPlugin's mulsh),
# `zmxearly` the same with ZmXPlugin's result bypassed from EXECUTE (the timing comparison);
# `zmx2` adds ZM-X v2's packed byte ops (min8u, max8u, key8, perm8: PEREGRINE only, written from MEMORY);
# `zmx3` adds ZM-X v3's RGB565 ops (add565s, sub565s, avg565, scale565) and v2 with them (PEREGRINE only);
# `tcm` adds a tightly coupled data port at 0x9E000000 (ZmTcm.scala, docs/hardware/studies/BARD_BRAM_STUDY.md);
# `eb` resolves branches in EXECUTE (one cycle less a mispredict), `shex` gives the shifter's result
# in EXECUTE (docs/hardware/studies/BARD_CPI_STUDY.md).
# Writes build/vexgen/VexRiscv_<name>.v for each spec; one sbt session for all.
set -euo pipefail
FPGA="$(cd "$(dirname "$0")/.." && pwd)"
T="$FPGA/.tools"
[ -x "$T/jdk/bin/java" ] && [ -x "$T/sbt/bin/sbt" ] || { echo "vexgen: run ZM_VEXGEN=1 tools/setup.sh" >&2; exit 2; }
export JAVA_HOME="$T/jdk" PATH="$T/jdk/bin:$T/sbt/bin:$PATH" COURSIER_CACHE="$T/coursier"
export SBT_OPTS="-Xmx2g -Dsbt.global.base=$T/sbt-home -Dsbt.ivy.home=$T/ivy2 -Dsbt.boot.directory=$T/sbt-boot"
out="$FPGA/build/vexgen"
mkdir -p "$out"
cmds=()
for spec in "$@"; do
    IFS=: read -r name isz iways dsz dways flags <<<"$spec"
    opts=""
    for f in ${flags//,/ }; do
        case $f in
            seal) opts+=" --seal" ;;
            relaxpc) opts+=" --relaxedPc" ;;
            nopred) opts+=" --prediction NONE" ;;
            dynpred) opts+=" --prediction DYNAMIC_TARGET" ;;
            h8) opts+=" --historyRamSizeLog2 8" ;;
            fpu) opts+=" --fpu" ;;
            double) opts+=" --double" ;;
            fpupipe) opts+=" --fpuPipe" ;;
            roundpipe) opts+=" --roundPipe" ;;
            dmux) opts+=" --dMux" ;;
            addpipe) opts+=" --addPipe" ;;
            mulpipe) opts+=" --mulPipe" ;;
            backpipe) opts+=" --backPipe" ;;
            mergepipe) opts+=" --mergePipe" ;;
            singlefast) opts+=" --singleFast" ;;
            divdirect) opts+=" --divDirect" ;;
            brk=*) opts+=" --brk ${f#brk=}" ;;
            snd) opts+=" --prefix ZmSnd_" ;;
            vu) opts+=" --prefix ZmVu_" ;;
            nodiv) opts+=" --noDiv" ;;
            zmx) opts+=" --zmx" ;;
            zmxearly) opts+=" --zmxEarly" ;;
            zmx2) opts+=" --zmx2" ;;
            zmx3) opts+=" --zmx3" ;;
            tcm) opts+=" --dTcm" ;;
            eb) opts+=" --earlyBranch" ;;
            shex) opts+=" --shiftEarly" ;;
            *) echo "vexgen: unknown flag $f in $spec" >&2; exit 2 ;;
        esac
    done
    cmds+=("runMain zm.GenZm --iCacheSize $isz --iWays $iways --dCacheSize $dsz --dWays $dways$opts --outputFile VexRiscv_$name --targetDirectory $out")
done
# The pinned VexRiscv, copied to build/vexgen_src/ with vexgen/patches/*.patch applied (build.sbt builds the
# copy): a patch only adds parameters whose defaults keep every older netlist byte for byte.
src="$FPGA/build/vexgen_src/VexRiscv"
mkdir -p "$src"
rsync -a --delete --exclude .git --exclude target --exclude 'src/test' --exclude doc --exclude scripts --exclude assets \
    "$FPGA/third_party/VexRiscv/" "$src/"
for p in "$FPGA"/vexgen/patches/*.patch; do patch -s -p1 -d "$src" <"$p"; done
cd "$FPGA/vexgen" && sbt -batch "${cmds[@]}"
