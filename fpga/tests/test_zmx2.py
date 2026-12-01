"""ZM-X v2 on PEREGRINE's cart core (vexgen `zmx2`: ZmXPlugin v2), against its twins.

tests/zmx/zmx2.c runs on the core in Verilator (tests/tb/dcache_tb.cpp): min8u, max8u, key8 and
perm8 over all pairs of 16 edge words and 2048 random pairs, checked on the core against
cycles/zmx_twin.h, then v2 -> v2, v1 -> v2, v2 -> v1, v2 -> store -> load and v2 -> branch back to
back, then the encodings next to v2 (each must trap). The core's per-op hashes must equal
tests/zmx/zmx2_equiv.zig's over libs/zig/zmx.zig: RTL = C twin = Zig spec. Every `Zmx2` netlist in
build/vexgen is run (the release candidates). ZM_RTL_BREAK=1: KESTREL's core (no v2) must trap
every op, and a C twin / Zig spec broken one rule at a time must be caught.

Needs Verilator, riscv64-unknown-elf-gcc, zig and the netlists (fpga/Makefile vexgen-peregrine).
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
from test_zmx import BUILD, FPGA, SRC, ZIG, ZMX_ZIG, _run, _tb  # after the path insert: the same harness

CORES = sorted(p.stem.removeprefix("VexRiscv_") for p in (FPGA / "build/vexgen").glob("VexRiscv_*Zmx2*.v"))
KESTREL = "I16w2D16w2SealFpuZmxE"  # the release core of both boards today: ZM-X v1 only
N_OPS = 4
C_MUTANTS = [  # (id, text in zmx_twin.h, broken text)
    (
        "key8_keys_ff",
        "else if (op == ZMX_F7_KEY8) l = x ? x : y;",
        "else if (op == ZMX_F7_KEY8) l = x != 255u ? x : y;",
    ),
    ("perm8_wraps_mod_4", "else l = y < 4u ? (a >> (8u * y)) & 255u : 0u;", "else l = (a >> (8u * (y & 3u))) & 255u;"),
    (
        "min8u_signed",
        "if (op == ZMX_F7_MIN8U) l = x < y ? x : y;",
        "if (op == ZMX_F7_MIN8U) l = (int8_t)x < (int8_t)y ? x : y;",
    ),
]
ZIG_MUTANTS = [("max8u_is_min", "@max(lane(a, i), lane(b, i))", "@min(lane(a, i), lane(b, i))")]


def _elf(inc: Path, tag: str, core: str = "") -> Path:
    """core: a Zmx23 netlist (v2 + ZM-X v3) has funct7 12..15, so the 'next free' encodings move."""
    BUILD.mkdir(parents=True, exist_ok=True)
    v3 = "Zmx23" in core
    elf = BUILD / f"zmx2_{tag}{'_v3core' if v3 else ''}.elf"
    cmd = ["riscv64-unknown-elf-gcc", "-march=rv32im_zicsr", "-mabi=ilp32", "-O2", "-nostdlib", "-ffreestanding"]
    cmd += ["-DZMX3_CORE"] if v3 else []
    cmd += [f"-I{inc}", "-T", str(FPGA / "tests/dcache/link.ld"), "start.S", "zmx2.c", "-lgcc", "-o", str(elf)]
    subprocess.run(cmd, cwd=SRC, check=True, capture_output=True)
    return elf


def _spec_hashes(zmx_zig: Path, tag: str) -> list[int]:
    if shutil.which(ZIG) is None and not Path(ZIG).exists():
        pytest.skip("needs zig")
    out = BUILD / f"equiv2_{tag}"
    out.mkdir(parents=True, exist_ok=True)
    cmd = [ZIG, "build-exe", "-OReleaseSafe", "--dep", "zmx", f"-Mroot={SRC / 'zmx2_equiv.zig'}", f"-Mzmx={zmx_zig}"]
    subprocess.run([*cmd, f"-femit-bin={out / 'zmx2_equiv'}"], cwd=out, check=True, capture_output=True)
    r = subprocess.run([str(out / "zmx2_equiv")], capture_output=True, text=True, check=True)
    return [int(v) for v in re.findall(r"^HASH (\d+)$", r.stderr, re.MULTILINE)]


def _core(name: str) -> Path:
    return _tb(name, FPGA / f"build/vexgen/VexRiscv_{name}.v")


@pytest.mark.parametrize("name", CORES or ["(no Zmx2 netlist)"])
def test_every_v2_op_and_chain_on_the_core_matches_the_c_twin(name: str) -> None:
    code, rep, out = _run(_core(name), _elf(FPGA / "cycles", "real", name))
    assert code == 0, f"exit {code}: mismatches {rep[N_OPS]}, first (op, a, b, core, twin) {rep[N_OPS + 2 :]}\n{out}"
    assert rep[N_OPS] == 0 and rep[N_OPS + 1] == 6, out


@pytest.mark.parametrize("name", CORES or ["(no Zmx2 netlist)"])
def test_the_core_matches_the_zig_spec(name: str) -> None:
    _, rep, out = _run(_core(name), _elf(FPGA / "cycles", "real", name))
    assert rep[:N_OPS] == _spec_hashes(ZMX_ZIG, "real"), out


_BREAK = pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")


@_BREAK
def test_kestrels_core_traps_every_v2_op() -> None:
    code, _, out = _run(_core(KESTREL), _elf(FPGA / "cycles", "real"))
    assert code == 1, f"a core without v2 passed: the test proves nothing\n{out}"  # 1: a mismatch


@_BREAK
@pytest.mark.parametrize(("mut", "old", "new"), C_MUTANTS, ids=[m[0] for m in C_MUTANTS])
def test_a_broken_c_twin_is_caught(mut: str, old: str, new: str) -> None:
    if not CORES:
        pytest.skip("needs a Zmx2 netlist")
    work = BUILD / "mutants2" / mut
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
        pytest.skip("needs a Zmx2 netlist")
    work = BUILD / "mutants2" / f"zig_{mut}"
    work.mkdir(parents=True, exist_ok=True)
    text = ZMX_ZIG.read_text()
    assert text.count(old) == 1, f"{mut}: the text to break is not unique"
    (work / "zmx.zig").write_text(text.replace(old, new))
    (work / "zmx3.zig").write_text((ZMX_ZIG.parent / "zmx3.zig").read_text())  # zmx.zig re-exports v3 from it
    _, rep, _ = _run(_core(CORES[0]), _elf(FPGA / "cycles", "real", CORES[0]))
    assert rep[:N_OPS] != _spec_hashes(work / "zmx.zig", f"zig_{mut}"), f"{mut} went unnoticed"


CART_CALLS = {"w2c_env_zmMin8u(e, a, b)": 8, "w2c_env_zmMax8u(e, a, b)": 9, "w2c_env_zmKey8(e, a, b)": 10,
              "w2c_env_zmPerm8(e, a, b)": 11}  # fmt: skip


def _objdump(defs: list[str]) -> str:
    if shutil.which("riscv64-unknown-elf-gcc") is None:
        pytest.skip("needs riscv64-unknown-elf-gcc")
    BUILD.mkdir(parents=True, exist_ok=True)
    src = '#include <stdint.h>\n#include "zm_variant.h"\nstruct w2c_env;\n'
    src += "#ifndef ZM_ZMX2\nuint32_t w2c_env_zmMin8u(struct w2c_env*, uint32_t, uint32_t);\n#endif\n"  # the ROM call
    for i, call in enumerate(CART_CALLS):
        src += (
            f"uint32_t f{i}(struct w2c_env* e, uint32_t a, uint32_t b) {{ return {call}; }}\n"
            if i == 0
            else f"#ifdef ZM_ZMX2\nuint32_t f{i}(struct w2c_env* e, uint32_t a, uint32_t b) {{ (void)e; return {call}; }}\n#endif\n"
        )
    (BUILD / "calls2.c").write_text(src)
    cmd = ["riscv64-unknown-elf-gcc", "-march=rv32im", "-mabi=ilp32", "-O2", *defs, f"-I{FPGA / 'cycles'}", "-c"]
    subprocess.run([*cmd, str(BUILD / "calls2.c"), "-o", str(BUILD / "calls2.o")], check=True, capture_output=True)
    return subprocess.run(["riscv64-unknown-elf-objdump", "-dr", str(BUILD / "calls2.o")], capture_output=True,
                          text=True, check=True).stdout  # fmt: skip


def test_a_zmx2_cart_build_turns_each_v2_import_into_one_op() -> None:
    dis = _objdump(["-DZM_ZMX", "-DZM_ZMX2"])
    for i, f7 in enumerate(CART_CALLS.values()):
        body = dis.split(f"<f{i}>:")[1].split("\n\n")[0]
        words = [int(w, 16) for w in re.findall(r"^\s*[0-9a-f]+:\s+([0-9a-f]{8})\s", body, re.MULTILINE)]
        ops = [w for w in words if w & 0x7F == 0x0B]
        assert len(ops) == 1 and (ops[0] >> 12) & 7 == 0 and ops[0] >> 25 == f7, f"f{i}:\n{body}"


def test_a_kestrel_cart_build_calls_the_rom_twin_and_emits_no_v2_op() -> None:
    dis = _objdump(["-DZM_ZMX"])  # what BOARD=kestrel builds: ZM_ZMX2 unset
    body = dis.split("<f0>:")[1].split("\n\n")[0]
    assert not [
        w for w in re.findall(r"^\s*[0-9a-f]+:\s+([0-9a-f]{8})\s", body, re.MULTILINE) if int(w, 16) & 0x7F == 0x0B
    ]
    assert "R_RISCV_CALL" in body and "w2c_env_zmMin8u" in body, body
