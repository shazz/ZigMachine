"""ZM-X v3, measured on the true-colour loops it was chosen for (tests/zmx/bench3.c): a radial-blur
pass, an additive glow, a fade, each at 320x200 RGB565 on a `Zmx23` core in Verilator (read wait
32: a ~48-cycle line miss), the best plain rv32im SWAR against -DZMX3. Prints cycles a pixel and
pins the claims: both builds draw the same bytes, and v3 is faster on each.
Needs the Zmx23 netlist (fpga/Makefile vexgen-peregrine-zmx3)."""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_zmx import BUILD, FPGA, SRC, _tb  # after the path insert
from test_zmx3 import CORES

KERNELS = {1: "blur", 2: "glow", 3: "fade"}
PX = 320 * 200
Run = dict[int, tuple[int, int]]  # kernel -> (cycles, hash)


def _bench(core: str, v3: bool) -> Run:
    BUILD.mkdir(parents=True, exist_ok=True)
    elf = BUILD / f"bench3{'_v3' if v3 else ''}.elf"
    cmd = ["riscv64-unknown-elf-gcc", "-march=rv32im_zicsr", "-mabi=ilp32", "-O2", "-nostdlib", "-ffreestanding"]
    cmd += [*(["-DZMX3"] if v3 else []), "-T", str(FPGA / "tests/dcache/link.ld")]
    subprocess.run([*cmd, "start.S", "bench3.c", "-lgcc", "-o", str(elf)], cwd=SRC, check=True, capture_output=True)
    tb = _tb(core, FPGA / f"build/vexgen/VexRiscv_{core}.v")
    r = subprocess.run([str(tb), str(elf), "0", "32"], capture_output=True, text=True, timeout=3600,
                       env={"ZM_TB_CYCLES": "200000000"}, check=False)  # fmt: skip
    assert r.returncode == 0, r.stdout
    rep = [int(v) for v in re.findall(r"^REPORT (\d+)$", r.stdout, re.MULTILINE)]
    return {rep[i]: (rep[i + 1], rep[i + 2]) for i in range(0, len(rep), 3)}


@pytest.fixture(scope="module")
def runs() -> tuple[Run, Run]:
    if not CORES:
        pytest.skip("needs a Zmx23 netlist")
    core = next((c for c in CORES if c.endswith("E")), CORES[0])
    return _bench(core, False), _bench(core, True)


def test_print_the_table(runs: tuple[Run, Run]) -> None:
    plain, v3 = runs
    for k, name in KERNELS.items():
        print(
            f"{name:7} plain {plain[k][0] / PX:5.2f} c/px | v3 {v3[k][0] / PX:5.2f} c/px | x{plain[k][0] / v3[k][0]:.2f}"
        )


def test_both_builds_write_the_same_bytes(runs: tuple[Run, Run]) -> None:
    plain, v3 = runs
    assert {k: plain[k][1] for k in KERNELS} == {k: v3[k][1] for k in KERNELS}


def test_v3_is_faster_on_every_loop_it_was_chosen_for(runs: tuple[Run, Run]) -> None:
    plain, v3 = runs
    assert all(v3[k][0] < plain[k][0] for k in KERNELS), {KERNELS[k]: (plain[k][0], v3[k][0]) for k in KERNELS}
