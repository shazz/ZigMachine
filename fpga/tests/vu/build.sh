#!/bin/sh
# tests/vu/build.sh <track.ktrk> <out dir> [mcpu] [zmx]: the VU bench's ELF (apps/zig/racer_vu.zig + the track blob).
# mcpu: generic_rv32+m (the VU: rv32im, the default) or generic_rv32+zmmul (BARD-class, no divider);
# SERVE=1 (env): the SoC's server loop on the VU's registers (apps/zig/racer_vu_serve.zig: the cart's disk ships it).
# JOB=1 (env): the whole-frame job program (apps/zig/racer_vu_job.zig: no track blob, <track.ktrk> unused).
# VU_BREAK=mulsh (env): the mutant, mulsh16 as the Q15 op (tests/test_vu_bench.py, ZM_RTL_BREAK=1);
# VU_BREAK=globals: the job's globals block not applied (tests/test_vu_frame.py).
# zmx: 1 = the core has ZM-X, the racer's mulsh16 is its custom-0 op (vexgen `zmx`), 0 (default) = plain rv32.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
ZIG=${ZIG:-$HOME/.local/zig/0.16.0/zig}
TRK=$1; OUT=$2; MCPU=${3:-generic_rv32+m}; ZMX=${4:-0}
mkdir -p "$OUT"
ROOTSRC=racer_vu.zig; [ "${JOB:-}" = 1 ] && ROOTSRC=racer_vu_job.zig; [ "${SERVE:-}" = 1 ] && ROOTSRC=racer_vu_serve.zig && JOB=1
[ "$ZMX" = 1 ] && Z=true || Z=false
[ "${VU_BREAK:-}" = mulsh ] && B=true || B=false
[ "${VU_BREAK:-}" = globals ] && G=true || G=false
printf "pub const zmx = %s;\npub const break_mulsh = %s;\npub const break_globals = %s;\n" $Z $B $G > "$OUT/vu_opts.zig"
MARCH=rv32im; [ "$MCPU" = "generic_rv32+zmmul" ] && MARCH=rv32i_zmmul
"$ZIG" build-obj -target riscv32-freestanding-none -mcpu="$MCPU" -O ReleaseFast -fno-stack-check -fsingle-threaded \
    -fno-unwind-tables -fcompiler-rt -ffunction-sections --cache-dir "$OUT/zig-cache" --dep vu_opts -Mroot="$ROOT/apps/zig/$ROOTSRC" -Mvu_opts="$OUT/vu_opts.zig" -femit-bin="$OUT/racer_vu.o"
[ "${JOB:-}" = 1 ] && : > "$OUT/track.bin" || cp "$TRK" "$OUT/track.bin"
(cd "$OUT" && riscv64-unknown-elf-ld -m elf32lriscv -r -b binary track.bin -o track.o)
riscv64-unknown-elf-objcopy --rename-section .data=.data.vu_track,alloc,load,readonly,data,contents \
    --redefine-sym _binary_track_bin_start=vu_track_start --redefine-sym _binary_track_bin_end=vu_track_end \
    --set-section-alignment .data.vu_track=16 "$OUT/track.o"
riscv64-unknown-elf-gcc -march=$MARCH -mabi=ilp32 -nostdlib -ffreestanding -Wl,--gc-sections -T "$HERE/link.ld" "$HERE/start.S" \
    "$OUT/racer_vu.o" "$OUT/track.o" -lgcc -o "$OUT/racer_vu.elf"
