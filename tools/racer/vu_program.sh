#!/bin/sh
# The racer's VU1 program (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md): apps/zig/racer_vu_serve.zig, the job
# server the cart's disk ships (RACERVU.ZVU, tools/mkdisks.sh), built for the VU core (rv32im + ZM-X mulsh, ReleaseFast)
# with Zig alone (its compiler_rt, fpga/tests/vu/start.S and link.ld), as a ZVU file: libs/zig/vu_job.zig's Header
# (magic, image bytes, footprint = __vu_end - 0x40000000, a reserved word) then the image.
#   tools/racer/vu_program.sh [out]     default apps/zig/assets/screens/racer/racervu.zvu
#   tools/racer/vu_program.sh --check   the committed file is what this tree builds (build.sh's racer gate)
set -e
cd "$(dirname "$0")/../.."
ZIG=${ZIG:-$HOME/.local/zig/0.16.0/zig}
DEST=apps/zig/assets/screens/racer/racervu.zvu
CHECK=""
[ "$1" = "--check" ] && CHECK=1 && shift
OUT=${1:-$DEST}
W=$(mktemp -d "${TMPDIR:-/tmp}/vuprog.XXXXXX")
trap 'rm -rf "$W"' EXIT
printf 'pub const zmx = true;\npub const break_mulsh = false;\npub const break_globals = false;\n' >"$W/vu_opts.zig"
"$ZIG" build-exe -target riscv32-freestanding-none -mcpu=generic_rv32+m -O ReleaseFast -fno-stack-check -fsingle-threaded \
    -fno-unwind-tables -fcompiler-rt -ffunction-sections --gc-sections -fno-entry -T fpga/tests/vu/link.ld --cache-dir "$W/cache" \
    --dep vu_opts fpga/tests/vu/start.S -Mroot=apps/zig/racer_vu_serve.zig -Mvu_opts="$W/vu_opts.zig" -femit-bin="$W/vu.elf"
"$ZIG" objcopy -O binary "$W/vu.elf" "$W/vu.bin"
python3 - "$W/vu.elf" "$W/vu.bin" "$W/out.zvu" <<'PY'
import struct, sys
elf, img = open(sys.argv[1], "rb").read(), open(sys.argv[2], "rb").read()
shoff, shentsize, shnum, shstrndx = struct.unpack_from("<IxxxxxxHHH", elf, 0x20)[0], *struct.unpack_from("<HHH", elf, 0x2E)
secs = [struct.unpack_from("<IIIIIIIIII", elf, shoff + i * shentsize) for i in range(shnum)]
symtab = next(s for s in secs if s[1] == 2)  # SHT_SYMTAB
strtab = secs[symtab[6]]
end = None
for i in range(symtab[5] // 16):
    name, value = struct.unpack_from("<II", elf, symtab[4] + 16 * i)
    n = elf[strtab[4] + name : elf.index(b"\0", strtab[4] + name)]
    if n == b"__vu_end":
        end = value
assert end is not None, "no __vu_end: fpga/tests/vu/link.ld"
footprint = end - 0x40000000
img += b"\0" * (-len(img) % 4)
open(sys.argv[3], "wb").write(struct.pack("<IIII", 0x50565A4D, len(img), footprint, 0) + img)
PY
if [ -n "$CHECK" ]; then
    cmp -s "$W/out.zvu" "$DEST" || { echo "vu_program: $DEST is stale: run tools/racer/vu_program.sh"; exit 1; }
    echo "vu_program: $DEST is current ($(wc -c <"$DEST") bytes)"
else
    cp "$W/out.zvu" "$OUT"
    echo "vu_program: $OUT ($(wc -c <"$OUT") bytes)"
fi
