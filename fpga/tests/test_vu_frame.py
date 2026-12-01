"""PEREGRINE's VU core runs a whole racer frame's geometry job bit for bit (R85 phase C, PEREGRINE_VU.md).

tests/vu/snap.mjs drives the real cart (site/carts/demo-racer.wasm on the node machine) into a scenario with its VU path
on and held, and dumps the cart's memory between the job's post and its serve, then after the cart serves it itself
(apps/zig/scenes/racer/vujob.zig as wasm). The VU's program (apps/zig/racer_vu_job.zig: the same vujob.zig, rv32im +
ZM-X) runs the job on the VU netlist in Verilator (tests/tb/vu_tb.cpp: the cart's memory at address 0, the VU's own
map) from the first dump; its answer (error, records, breaks, the frame's counts), its POLY list and its break list
must equal the cart's byte for byte. Scenarios: an oval race on the AI pilot (8 cars, shadows, smoke), the same from
the cockpit (near-plane clips), the grid (the pack bunched in front), the stress city's flyby at R 8, and GLACIER at R 5
with knobs off their defaults (haze on, scenery hidden, far-car knobs, decals off, LIT shading, shadow headroom).
ZM_RTL_BREAK=1: the program built with mulsh16 as the Q15 op, and one that ignores the job's globals block (on the
knobs frame), must be caught.

Needs node, Verilator, riscv64-unknown-elf-gcc, zig, site/carts/demo-racer.wasm built from this tree (./build.sh --fast)
and build/vexgen/VexRiscv_VuD16Dyn8SxZmxT.v (make vexgen-vu); skips without them.
"""

import os
import re
import shutil
import struct
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
ROOT = FPGA.parent
BUILD = FPGA / "build" / "tests" / "vu_frame"
ZIG = os.environ.get("ZIG", str(Path.home() / ".local/zig/0.16.0/zig"))
NETLIST = FPGA / "build/vexgen/VexRiscv_VuD16Dyn8SxZmxT.v"
CART = ROOT / "site/carts/demo-racer.wasm"
TB_SRC = FPGA / "tests/tb/vu_tb.cpp"
TOOLS = [t for t in ("verilator", "riscv64-unknown-elf-gcc", "node") if shutil.which(t) is None]
SCENARIOS = ("race", "cockpit", "grid", "city", "knobs")
ERR_LAYOUT = 2


def _need() -> None:
    missing = TOOLS + [str(p) for p in (NETLIST, CART, Path(ZIG)) if not p.exists()]
    if missing:
        pytest.skip(f"needs {', '.join(missing)}")


def _tb() -> Path:
    obj = BUILD / "obj"
    exe = obj / "vu_tb"
    if exe.exists() and exe.stat().st_mtime > max(NETLIST.stat().st_mtime, TB_SRC.stat().st_mtime):
        return exe
    obj.mkdir(parents=True, exist_ok=True)
    cmd = ["verilator", "--cc", "--exe", "--build", "-j", "4", "-O2", "-Wno-fatal", "-Wno-lint", "-Wno-style"]
    cmd += ["--top-module", "ZmVu_VexRiscv", "--prefix", "VVexRiscv", "--Mdir", str(obj), "-o", "vu_tb", str(NETLIST), str(TB_SRC)]
    subprocess.run(cmd, check=True, capture_output=True)
    return exe


def _elf(tag: str, brk: str = "", serve: bool = False) -> Path:
    out = BUILD / tag
    env = {**os.environ, "ZIG": ZIG, "JOB": "1", "VU_BREAK": brk, "SERVE": "1" if serve else ""}
    subprocess.run([str(FPGA / "tests/vu/build.sh"), "-", str(out), "generic_rv32+m", "1"], check=True,
                   capture_output=True, env=env)  # fmt: skip
    return out / "racer_vu.elf"


def _snap(scenario: str) -> tuple[Path, int]:
    out = BUILD / f"snap_{scenario}"
    r = subprocess.run(["node", str(FPGA / "tests/vu/snap.mjs"), str(out), scenario], cwd=ROOT, capture_output=True,
                       text=True, check=True, timeout=600)  # fmt: skip
    return out, int(re.search(r"^JOB (\d+)$", r.stdout, re.MULTILINE).group(1))


def _answer(mem: bytes, job: int) -> tuple[object, ...]:
    w = struct.unpack_from("<21I", mem, job)
    err, lst, brk, n, nb = w[2], w[14], w[15], w[18], w[19]
    return err, n, nb, mem[job + 92 : job + 124], mem[lst : lst + 40 * n], mem[brk : brk + 2 * nb]


def _vu(elf: Path, snap: Path, job: int) -> tuple[object, ...]:
    dump = snap / f"vu_{elf.parent.name}.bin"
    r = subprocess.run([str(_tb()), str(elf), "2", "32", str(snap / "pre.bin"), str(job), str(dump)], capture_output=True,
                       text=True, timeout=1800, check=False, env={**os.environ, "ZM_TB_CYCLES": "400000000"})  # fmt: skip
    assert "EXIT" in r.stdout, r.stdout[-400:]
    return _answer(dump.read_bytes(), job)


@pytest.mark.parametrize("scenario", SCENARIOS)
def test_vu_frame_job_equals_the_carts_serve(scenario: str) -> None:
    _need()
    snap, job = _snap(scenario)
    vu = _vu(_elf("zmx"), snap, job)
    if vu[0] == ERR_LAYOUT:
        pytest.skip("site/carts/demo-racer.wasm predates vujob.zig's layout: ./build.sh --fast")
    cart = _answer((snap / "post.bin").read_bytes(), job)
    assert cart[0] == 0 and cart[1] > 0, f"the cart's own serve: error {cart[0]}, {cart[1]} records"
    assert vu[:3] == cart[:3], f"error / records / breaks: VU {vu[:3]}, cart {cart[:3]}"
    assert vu[3:] == cart[3:], "the counts, the POLY list or the break list differ"
    if scenario in ("race", "cockpit", "grid"):
        assert cart[2] > 0, "a race frame has shadow and smoke breaks"


def test_the_socs_server_loop_answers_the_same_through_its_registers() -> None:
    """apps/zig/racer_vu_serve.zig, the program the cart's disk ships: kicked through VU_REGS (vu_tb's model of
    soc/zm_vu_regs.py), it answers the race frame's job as the cart did, and stops at DONE."""
    _need()
    snap, job = _snap("race")
    vu = _vu(_elf("serve", serve=True), snap, job)
    if vu[0] == ERR_LAYOUT:
        pytest.skip("site/carts/demo-racer.wasm predates vujob.zig's layout: ./build.sh --fast")
    assert vu == _answer((snap / "post.bin").read_bytes(), job)


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_mulsh_q15_frame_is_caught() -> None:
    _need()
    snap, job = _snap("race")
    assert _vu(_elf("break_mulsh", "mulsh"), snap, job)[3:] != _answer((snap / "post.bin").read_bytes(), job)[3:]


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_globals_block_ignored_is_caught() -> None:
    _need()
    snap, job = _snap("knobs")
    assert _vu(_elf("break_globals", "globals"), snap, job)[3:] != _answer((snap / "post.bin").read_bytes(), job)[3:]
