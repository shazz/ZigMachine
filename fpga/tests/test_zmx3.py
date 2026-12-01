"""ZM-X v3 on PEREGRINE's cart core (vexgen `zmx3`: ZmX3Plugin, RGB565), against its twins.

tests/zmx/zmx3.c runs on the core in Verilator (tests/tb/dcache_tb.cpp): add565s, sub565s, avg565
and scale565 over all pairs of 16 565 edge words and 2048 random pairs, checked on the core against
cycles/zmx_twin.h, then v3 -> v3, v1 -> v3, v3 -> v2, v3 -> store -> load and v3 -> branch back to
back, then the encodings next to v3 (each must trap). The core's per-op hashes must equal
tests/zmx/zmx3_equiv.zig's over libs/zig/zmx3.zig: RTL = C twin = Zig spec. Every `Zmx23` netlist
in build/vexgen is run. ZM_RTL_BREAK=1: the v2-only core must trap every op, and a C twin / Zig spec
broken one rule at a time must be caught.

Needs Verilator, riscv64-unknown-elf-gcc, zig and the netlists (fpga/Makefile vexgen-peregrine-zmx3).
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_zmx import BUILD, FPGA, SRC, ZIG, _run, _tb  # after the path insert: the same harness

CORES = sorted(p.stem.removeprefix("VexRiscv_") for p in (FPGA / "build/vexgen").glob("VexRiscv_*Zmx23*.v"))
V2_ONLY = "I16w2D32w4SealFpuZmx2E"  # PEREGRINE_ALL_SYS111's core: ZM-X v1 + v2, no v3
N_OPS = 4
C_MUTANTS = [  # (id, text in zmx_twin.h, broken text)
    ("add565s_clamps_green_at_31", "l = x + y > max ? max : x + y;", "l = x + y > 31u ? 31u : x + y;"),
    ("avg565_rounds_up", "else if (op == ZMX_F7_AVG565) l = (x + y) >> 1;", "else if (op == ZMX_F7_AVG565) l = (x + y + 1u) >> 1;"),
    ("scale565_by_s", "uint32_t r = 0, k = (b & 255u) + 1u;", "uint32_t r = 0, k = b & 255u;"),
]
ZIG_MUTANTS = [("sub565s_wraps", "return if (x > y) x - y else 0;", "return (x -% y) & 0x3F;")]


ZMX3_ZIG = FPGA.parent / "libs/zig/zmx3.zig"


def _elf(inc: Path, tag: str, core: str = "") -> Path:
    del core  # zmx3.c is the same program on every core
    BUILD.mkdir(parents=True, exist_ok=True)
    elf = BUILD / f"zmx3_{tag}.elf"
    cmd = ["riscv64-unknown-elf-gcc", "-march=rv32im_zicsr", "-mabi=ilp32", "-O2", "-nostdlib", "-ffreestanding"]
    cmd += [f"-I{inc}", "-T", str(FPGA / "tests/dcache/link.ld"), "start.S", "zmx3.c", "-lgcc", "-o", str(elf)]
    subprocess.run(cmd, cwd=SRC, check=True, capture_output=True)
    return elf


def _spec_hashes(zmx_zig: Path, tag: str) -> list[int]:
    if shutil.which(ZIG) is None and not Path(ZIG).exists():
        pytest.skip("needs zig")
    out = BUILD / f"equiv3_{tag}"
    out.mkdir(parents=True, exist_ok=True)
    cmd = [ZIG, "build-exe", "-OReleaseSafe", "--dep", "zmx3", f"-Mroot={SRC / 'zmx3_equiv.zig'}", f"-Mzmx3={zmx_zig}"]
    subprocess.run([*cmd, f"-femit-bin={out / 'zmx3_equiv'}"], cwd=out, check=True, capture_output=True)
    r = subprocess.run([str(out / "zmx3_equiv")], capture_output=True, text=True, check=True)
    return [int(v) for v in re.findall(r"^HASH (\d+)$", r.stderr, re.MULTILINE)]


def _core(name: str) -> Path:
    return _tb(name, FPGA / f"build/vexgen/VexRiscv_{name}.v")


@pytest.mark.parametrize("name", CORES or ["(no Zmx23 netlist)"])
def test_every_v3_op_and_chain_on_the_core_matches_the_c_twin(name: str) -> None:
    code, rep, out = _run(_core(name), _elf(FPGA / "cycles", "real", name))
    assert code == 0, f"exit {code}: mismatches {rep[N_OPS]}, first (op, a, b, core, twin) {rep[N_OPS + 2 :]}\n{out}"
    assert rep[N_OPS] == 0 and rep[N_OPS + 1] == 6, out


@pytest.mark.parametrize("name", CORES or ["(no Zmx23 netlist)"])
def test_the_core_matches_the_zig_spec(name: str) -> None:
    _, rep, out = _run(_core(name), _elf(FPGA / "cycles", "real", name))
    assert rep[:N_OPS] == _spec_hashes(ZMX3_ZIG, "real"), out


_BREAK = pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")


@_BREAK
def test_the_v2_only_core_traps_every_v3_op() -> None:
    code, _, out = _run(_core(V2_ONLY), _elf(FPGA / "cycles", "real"))
    assert code == 1, f"a core without v3 passed: the test proves nothing\n{out}"  # 1: a mismatch


@_BREAK
@pytest.mark.parametrize(("mut", "old", "new"), C_MUTANTS, ids=[m[0] for m in C_MUTANTS])
def test_a_broken_c_twin_is_caught(mut: str, old: str, new: str) -> None:
    if not CORES:
        pytest.skip("needs a Zmx23 netlist")
    work = BUILD / "mutants3" / mut
    work.mkdir(parents=True, exist_ok=True)
    text = (FPGA / "cycles/zmx_twin.h").read_text()
    assert text.count(old) == 1, f"{mut}: the text to break is not unique"
    (work / "zmx_twin.h").write_text(text.replace(old, new))
    code, _, out = _run(_core(CORES[0]), _elf(work, mut, CORES[0]))
    assert code == 1, f"{mut} went unnoticed\n{out}"


@_BREAK
@pytest.mark.parametrize(("mut", "old", "new"), ZIG_MUTANTS, ids=[m[0] for m in ZIG_MUTANTS])
def test_a_broken_zig_spec_is_caught(mut: str, old: str, new: str) -> None:
    if not CORES:
        pytest.skip("needs a Zmx23 netlist")
    work = BUILD / "mutants3" / f"zig_{mut}"
    work.mkdir(parents=True, exist_ok=True)
    text = ZMX3_ZIG.read_text()
    assert text.count(old) == 1, f"{mut}: the text to break is not unique"
    (work / "zmx.zig").write_text(text.replace(old, new))
    _, rep, _ = _run(_core(CORES[0]), _elf(FPGA / "cycles", "real", CORES[0]))
    assert rep[:N_OPS] != _spec_hashes(work / "zmx.zig", f"zig_{mut}"), f"{mut} went unnoticed"


CART_CALLS = {"w2c_env_zmAdd565s(e, a, b)": 12, "w2c_env_zmSub565s(e, a, b)": 13, "w2c_env_zmAvg565(e, a, b)": 14,
              "w2c_env_zmScale565(e, a, b)": 15}  # fmt: skip


def _objdump(defs: list[str]) -> str:
    if shutil.which("riscv64-unknown-elf-gcc") is None:
        pytest.skip("needs riscv64-unknown-elf-gcc")
    BUILD.mkdir(parents=True, exist_ok=True)
    src = '#include <stdint.h>\n#include "zm_variant.h"\nstruct w2c_env;\n'
    src += "#ifndef ZM_ZMX3\nuint32_t w2c_env_zmAdd565s(struct w2c_env*, uint32_t, uint32_t);\n#endif\n"  # the ROM call
    for i, call in enumerate(CART_CALLS):
        src += (
            f"uint32_t f{i}(struct w2c_env* e, uint32_t a, uint32_t b) {{ return {call}; }}\n"
            if i == 0
            else f"#ifdef ZM_ZMX3\nuint32_t f{i}(struct w2c_env* e, uint32_t a, uint32_t b) {{ (void)e; return {call}; }}\n#endif\n"
        )
    (BUILD / "calls3.c").write_text(src)
    cmd = ["riscv64-unknown-elf-gcc", "-march=rv32im", "-mabi=ilp32", "-O2", *defs, f"-I{FPGA / 'cycles'}", "-c"]
    subprocess.run([*cmd, str(BUILD / "calls3.c"), "-o", str(BUILD / "calls3.o")], check=True, capture_output=True)
    return subprocess.run(["riscv64-unknown-elf-objdump", "-dr", str(BUILD / "calls3.o")], capture_output=True,
                          text=True, check=True).stdout  # fmt: skip


def test_a_zmx3_cart_build_turns_each_v3_import_into_one_op() -> None:
    dis = _objdump(["-DZM_ZMX", "-DZM_ZMX2", "-DZM_ZMX3"])
    for i, f7 in enumerate(CART_CALLS.values()):
        body = dis.split(f"<f{i}>:")[1].split("\n\n")[0]
        words = [int(w, 16) for w in re.findall(r"^\s*[0-9a-f]+:\s+([0-9a-f]{8})\s", body, re.MULTILINE)]
        ops = [w for w in words if w & 0x7F == 0x0B]
        assert len(ops) == 1 and (ops[0] >> 12) & 7 == 0 and ops[0] >> 25 == f7, f"f{i}:\n{body}"


def test_a_v2_only_cart_build_calls_the_rom_twin_and_emits_no_v3_op() -> None:
    dis = _objdump(["-DZM_ZMX", "-DZM_ZMX2"])  # what a Zmx2-only core's board builds: ZM_ZMX3 unset
    body = dis.split("<f0>:")[1].split("\n\n")[0]
    assert not [
        w for w in re.findall(r"^\s*[0-9a-f]+:\s+([0-9a-f]{8})\s", body, re.MULTILINE) if int(w, 16) & 0x7F == 0x0B
    ]
    assert "R_RISCV_CALL" in body and "w2c_env_zmAdd565s" in body, body
