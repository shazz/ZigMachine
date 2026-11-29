#!/bin/bash
# tests/f64/rtbench/run.sh <core> <cpu: f (rv32imf, soft f64) | d (rv32imfd)>: RAYTRACE's three ZIGGY maths on
# the core (dcache_tb, built by tests/test_f64.py). Prints cycles a sample for Q16.16, f32 and f64.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); fpga=$(cd "$here/../../.." && pwd); rt="$fpga/../apps/zig/scenes/raytrace"
out="$fpga/build/tests/f64/rtbench_$2"; mkdir -p "$out"
zig=${ZIG:-$HOME/.local/zig/0.16.0/zig}
feat=$([ "$2" = d ] && echo "generic_rv32+m+f+d" || echo "generic_rv32+m+f")
abi=$([ "$2" = d ] && echo ilp32d || echo ilp32f); march=$([ "$2" = d ] && echo rv32imfd_zicsr || echo rv32imf_zicsr)
"$zig" build-obj -target riscv32-freestanding-none -mcpu=$feat -O ReleaseFast -fno-stack-check -fsingle-threaded \
    --dep trace --dep fixed --dep float --dep float64 -Mroot="$here/rt.zig" -Mtrace="$rt/trace.zig" -Mfixed="$rt/fixed.zig" \
    -Mfloat="$rt/float.zig" -Mfloat64="$rt/float64.zig" --cache-dir "$out/zc" -femit-bin="$out/rt.o"
riscv64-unknown-elf-gcc -march=$march -mabi=$abi -O2 -ffreestanding -T "$fpga/tests/f64/link.ld" \
    "$fpga/tests/zmx/start.S" "$here/main.c" "$out/rt.o" --specs=picolibc.specs -nostartfiles -lm -lgcc -Wl,--no-warn-rwx-segments -o "$out/rt.elf"
ZM_TB_CYCLES=2000000000 "$fpga/build/tests/f64/obj_$1/dcache_tb" "$out/rt.elf" | awk '/^REPORT/{v[n++]=$2} END{split("q16 f32 f64",m," "); for(i=0;i<3;i++) printf "%s %.0f cycles/sample (%d rays)\n", m[i+1], v[2*i]/256, v[2*i+1]}'
