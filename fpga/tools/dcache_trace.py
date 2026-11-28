"""A cart's ZIGGY D$ refills a frame on several D$ geometries, from the native host (R85, PEREGRINE).

    uv run python tools/dcache_trace.py ziggy racer obj --frames 240 [--every 240] [--no-flush]

The board's D$ is scarce to measure (a board-SoC sim is minutes a frame); this is the cheap model:
the cart's own wasm2c output, natively, with every load and memory.copy fed to tools/dcache_model.h
(five geometries at once, the 16 KiB 2-way baseline among them). It builds `make host CART=<cart>`
under the box's build lock, then a traced twin of cart.c beside it (build/host/<cart>/host_dt), and
prints one row a cart: refills a frame per geometry. What the model leaves out is listed in
dcache_model.h; a refill costs ~48 cycles on the board (BENCH_REPORTS.md), so refills x 48 is
the cycles a geometry can save at most.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

FPGA = Path(__file__).resolve().parent.parent
LOCK = Path("/home/matt/projects/ZigMachine/prototypes/_gate_logs/build.lock")
HOST = FPGA / "build/host"
CC = ["clang", "-std=c11", "-D_POSIX_C_SOURCE=200809L", "-O2", "-ffp-contract=off", "-w", "-DWASM_RT_USE_MMAP=0",
      "-DWASM_RT_MEMCHECK_BOUNDS_CHECK=1", "-DWASM_RT_MAX_CALL_STACK_DEPTH=10000"]  # fmt: skip
PATCHES = [  # (what wasm2c writes, what the traced twin adds), each must match exactly once
    ("    t1 result;", "    t1 result; dt_load((uint32_t)addr, sizeof(t1));"),
    (
        "  memmove(MEM_ADDR(dest, dest_addr, n), MEM_ADDR(src, src_addr, n), n);",
        "  dt_copy((uint32_t)src_addr, (uint32_t)n);\n  memmove(MEM_ADDR(dest, dest_addr, n), MEM_ADDR(src, src_addr, n), n);",
    ),
]
FRAME = re.compile(r"^(void w2c_cart_frame\([^)]*\) \{)$", re.MULTILINE)
ROW = re.compile(r"^DT (\S+) refills/frame ([\d.]+) loads/frame ([\d.]+)", re.MULTILINE)


class TraceError(RuntimeError):
    pass


def traced_source(text: str) -> str:
    """cart.c with the model's hooks; a wasm2c whose output moved is an error, never a silent no-trace."""
    for old, new in PATCHES:
        if text.count(old) != 1:
            raise TraceError(f"cart.c: {old.strip()!r} found {text.count(old)} times (wasm2c changed?)")
        text = text.replace(old, new)
    text, n = FRAME.subn(r"\1 dt_frame();", text)
    if n != 1:
        raise TraceError(f"cart.c: w2c_cart_frame found {n} times")
    return text


def build(cart: str) -> Path:
    env = {**os.environ, "PATH": f"{FPGA / '.tools/wabt/bin'}:{os.environ['PATH']}"}
    subprocess.run(["flock", str(LOCK), "make", "-s", "host", f"CART={cart}"], cwd=FPGA, env=env, check=True,
                   capture_output=True)  # fmt: skip
    d = HOST / cart
    (d / "cart_dt.c").write_text(traced_source((d / "cart.c").read_text()))
    wabt = FPGA / ".tools/wabt"
    inc = [f"-I{wabt / 'include'}", f"-I{wabt / 'share/wabt/wasm2c'}", "-Ihost", f"-I{HOST / 'common'}", f"-I{d}"]
    model = ["-include", str(FPGA / "tools/dcache_model.h")]
    subprocess.run([*CC, *inc, *model, "-c", str(d / "cart_dt.c"), "-o", str(d / "cart_dt.o")], cwd=FPGA, check=True)
    objs = (
        [d / n for n in ("host.o", "env.o", "boot.o", "host_io.o")]
        + sorted(d.glob("in_*.o"))
        + sorted(d.glob("bs_*.o"))
    )
    common = [HOST / "common" / n for n in ("machine.o", "rom.o", "rt.o", "rt-mem.o", "rt-exc.o", "sha256.o", "kfs.a")]
    exe = d / "host_dt"
    subprocess.run(["clang", *map(str, objs), str(d / "cart_dt.o"), *map(str, common), "-lm", "-lpthread", "-o", str(exe)],
                   check=True)  # fmt: skip
    return exe


def run(cart: str, frames: int, every: int, flush: bool, skip: int) -> dict[str, tuple[float, float]]:
    env = {**os.environ, "ZM_DT_FLUSH": "1" if flush else "0", "ZM_DT_SKIP": str(skip)}
    r = subprocess.run([str(build(cart)), cart, str(frames), str(every)], cwd=FPGA, env=env, capture_output=True,
                       text=True, timeout=3600, check=False)  # fmt: skip
    rows = {g: (float(rf), float(ld)) for g, rf, ld in ROW.findall(r.stderr)}
    if r.returncode or not rows:
        raise TraceError(f"{cart}: exit {r.returncode}, no DT rows\n{r.stderr[-2000:]}")
    return rows


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("carts", nargs="+")
    p.add_argument("--frames", type=int, default=240)
    p.add_argument("--every", type=int, default=240)
    p.add_argument("--skip", type=int, default=60, help="boot frames left out of the counts")
    p.add_argument("--no-flush", action="store_true", help="the D$ kept across frames (no vplan flush)")
    a = p.parse_args(argv)
    head = None
    for cart in a.carts:
        rows = run(cart, a.frames, a.every, not a.no_flush, a.skip)
        if head is None:
            head = list(rows)
            print("| cart | loads/frame | " + " | ".join(f"{g} refills" for g in head) + " |")
            print("|---|---:|" + "---:|" * len(head))
        print(
            f"| {cart} | {rows[head[0]][1]:,.0f} | " + " | ".join(f"{rows[g][0]:,.0f}" for g in head) + " |", flush=True
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
