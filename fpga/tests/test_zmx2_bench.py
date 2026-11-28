"""ZM-X v2, measured on the loops it was chosen for (tests/zmx/bench2.c): racer's shadow darken,
a colour-keyed sprite, a big-endian word stream, each at 320x200 on a `Zmx2` core in Verilator
(read wait 32: a ~48-cycle line miss), plain rv32im (today's cart code) against -DZMX2. Prints
cycles a pixel and pins the claims: both builds draw the same bytes, and v2 is faster on each.
Needs the Zmx2 netlists (fpga/Makefile vexgen-peregrine)."""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_zmx import BUILD, FPGA, SRC, _tb  # after the path insert
from test_zmx2 import CORES

KERNELS = {1: "darken", 2: "key", 3: "bswap"}
PX = 320 * 200
Run = dict[int, tuple[int, int]]  # kernel -> (cycles, hash)


def _bench(core: str, v2: bool) -> Run:
    BUILD.mkdir(parents=True, exist_ok=True)
    elf = BUILD / f"bench2{'_v2' if v2 else ''}.elf"
    cmd = ["riscv64-unknown-elf-gcc", "-march=rv32im_zicsr", "-mabi=ilp32", "-O2", "-nostdlib", "-ffreestanding"]
    cmd += [*(["-DZMX2"] if v2 else []), "-T", str(FPGA / "tests/dcache/link.ld")]
    subprocess.run([*cmd, "start.S", "bench2.c", "-lgcc", "-o", str(elf)], cwd=SRC, check=True, capture_output=True)
    tb = _tb(core, FPGA / f"build/vexgen/VexRiscv_{core}.v")
    r = subprocess.run([str(tb), str(elf), "0", "32"], capture_output=True, text=True, timeout=3600,
                       env={"ZM_TB_CYCLES": "200000000"}, check=False)  # fmt: skip
    assert r.returncode == 0, r.stdout
    rep = [int(v) for v in re.findall(r"^REPORT (\d+)$", r.stdout, re.MULTILINE)]
    return {rep[i]: (rep[i + 1], rep[i + 2]) for i in range(0, len(rep), 3)}


@pytest.fixture(scope="module")
def runs() -> tuple[Run, Run]:
    if not CORES:
        pytest.skip("needs a Zmx2 netlist")
    core = next((c for c in CORES if c.endswith("E")), CORES[0])
    return _bench(core, False), _bench(core, True)


def test_print_the_table(runs: tuple[Run, Run]) -> None:
    plain, v2 = runs
    for k, name in KERNELS.items():
        print(
            f"{name:7} plain {plain[k][0] / PX:5.2f} c/px | v2 {v2[k][0] / PX:5.2f} c/px | x{plain[k][0] / v2[k][0]:.2f}"
        )


def test_both_builds_write_the_same_bytes(runs: tuple[Run, Run]) -> None:
    plain, v2 = runs
    assert {k: plain[k][1] for k in KERNELS} == {k: v2[k][1] for k in KERNELS}


def test_v2_is_faster_on_every_loop_it_was_chosen_for(runs: tuple[Run, Run]) -> None:
    plain, v2 = runs
    assert all(v2[k][0] < plain[k][0] for k in KERNELS), {KERNELS[k]: (plain[k][0], v2[k][0]) for k in KERNELS}
