"""PEREGRINE's VU core (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md) runs the racer's geometry bit for bit.

The VU's program is the racer's own Zig source (apps/zig/scenes/racer/vubench.zig through apps/zig/racer_vu.zig),
built rv32im with ZM-X's mulsh (tests/vu/build.sh); the VU netlist (vexgen `VuI16D8Dyn8SxZmxT`, the chosen caches: PEREGRINE_VU.md) runs it in Verilator
on tests/tb/vu_tb.cpp (its map: the program window, the scratchpad on the TCM port) with a 32-cycle read wait (a D$ miss ~48 cycles, the board's DDR) and 2-cycle stores (posted). On a real track at
its eight fixed poses and four cockpit views (the near plane's clip and its i64 divide): the transform kernel over every vertex, then visibility, collect and sort. Every count and
CRC the core reports must equal the native host's build of the same source (apps/zig/racer_vu_host.zig).
ZM_RTL_BREAK=1: the program built with mulsh16 as the Q15 op (VU_BREAK=mulsh) must be caught.

Needs Verilator, riscv64-unknown-elf-gcc, zig and build/vexgen/VexRiscv_VuD16Dyn8SxZmxT.v
(make vexgen-vu); skips without them.
"""

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
ROOT = FPGA.parent
BUILD = FPGA / "build" / "tests" / "vu"
ZIG = os.environ.get("ZIG", str(Path.home() / ".local/zig/0.16.0/zig"))
NETLIST = FPGA / "build/vexgen/VexRiscv_VuI16D8Dyn8SxZmxT.v"
TRACK = ROOT / "apps/zig/assets/screens/racer/oval.ktrk"
TOOLS = [t for t in ("verilator", "riscv64-unknown-elf-gcc") if shutil.which(t) is None]
WORDS, POSES = 13, 12  # vubench.zig: the 8 fixed poses + 4 cockpit views
CYCLE_WORDS = range(4)  # the stage cycles: 0 on the host


def _need() -> None:
    if TOOLS or not NETLIST.exists() or not Path(ZIG).exists():
        pytest.skip(f"needs {', '.join(TOOLS) or NETLIST if not NETLIST.exists() else ZIG}")


def _tb() -> Path:
    obj = BUILD / "obj_vu"
    exe = obj / "vu_tb"
    tb_src = FPGA / "tests/tb/vu_tb.cpp"
    if exe.exists() and exe.stat().st_mtime > max(NETLIST.stat().st_mtime, tb_src.stat().st_mtime):
        return exe
    obj.mkdir(parents=True, exist_ok=True)
    cmd = ["verilator", "--cc", "--exe", "--build", "-j", "4", "-O2", "-Wno-fatal", "-Wno-lint", "-Wno-style"]
    cmd += ["--top-module", "ZmVu_VexRiscv", "--prefix", "VVexRiscv", "--Mdir", str(obj), "-o", "vu_tb"]
    cmd += [str(NETLIST), str(FPGA / "tests/tb/vu_tb.cpp")]
    subprocess.run(cmd, check=True, capture_output=True)
    return exe


def _elf(tag: str, brk: str = "") -> Path:
    out = BUILD / tag
    env = {**os.environ, "ZIG": ZIG, "VU_BREAK": brk}
    subprocess.run([str(FPGA / "tests/vu/build.sh"), str(TRACK), str(out), "generic_rv32+m", "1"], check=True,
                   capture_output=True, env=env)  # fmt: skip
    return out / "racer_vu.elf"


def _words(text: str) -> list[int]:
    return [int(v) for v in re.findall(r"^REPORT (\d+)$", text, re.MULTILINE)]


def _core(elf: Path) -> list[int]:
    env = {**os.environ, "ZM_TB_CYCLES": "400000000"}
    r = subprocess.run([str(_tb()), str(elf), "2", "32"], capture_output=True, text=True, timeout=1800, check=False,
                       env=env)  # fmt: skip
    assert r.returncode == 0, r.stdout[-400:]
    return _words(r.stdout)


def _host() -> list[int]:
    r = subprocess.run([ZIG, "run", str(ROOT / "apps/zig/racer_vu_host.zig"), "--", str(TRACK)], capture_output=True,
                       text=True, check=True, cwd=ROOT, timeout=600)  # fmt: skip
    return _words(r.stdout)


def _results(w: list[int]) -> list[int]:
    return [x for i, x in enumerate(w) if i % WORDS not in CYCLE_WORDS]


def test_vu_runs_the_racer_bit_exact() -> None:
    _need()
    core, host = _core(_elf("zmx")), _host()
    assert len(core) == len(host) == WORDS * POSES
    assert _results(core) == _results(host)
    assert all(core[k * WORDS + 6] > 0 for k in range(POSES)), "every pose keeps polygons"
    assert all(core[k * WORDS + 2] > 0 for k in range(POSES)), "the core's cycle counter ran"
    assert sum(core[k * WORDS + 10] for k in range(POSES)) >= 30, "the clip (and its i64 divide) ran"


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_mulsh_q15_is_caught() -> None:
    _need()
    assert _results(_core(_elf("break_mulsh", "mulsh"))) != _results(_host())
