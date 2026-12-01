"""VU1's whole SoC block runs a racer frame's job through its registers (R85 phase C, PEREGRINE_VU.md section 7).

tests/vu/block_top.py builds soc/zm_vu.py's VU with its real core, the registered map, the IO fence, the register block
and the posted bridge, the HP2 share (soc/zm_axi_share.py) and the DDR model (soc/zm_simaxi.py); tests/tb/vu_block_tb.cpp
plays ZIGGY on VU_WINDOW. The DDR model holds a snapshot of the cart's memory (tests/vu/snap.mjs: the job posted, not
served) at 0 and the VU's server program (apps/zig/racer_vu_serve.zig, the one the cart's disk ships) at PROG; ZIGGY
sets PROG / PSIZE / LIN, RUN, kicks the job twice (cold, then warm) and polls DONE. The job's answer, POLY list and
break list in the DDR model must equal the cart's own serve of the same job, byte for byte.
ZM_RTL_BREAK=1: the program with mulsh as the Q15 op must be caught.

Needs node, Verilator, riscv64-unknown-elf-gcc, zig, site/carts/demo-racer.wasm built from this tree and the VU netlist
(make vexgen-vu); skips without them.
"""

from __future__ import annotations

import os
import re
import shutil
import struct
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
ROOT = FPGA.parent
BUILD = FPGA / "build" / "tests" / "vu_block"
ZIG = os.environ.get("ZIG", str(Path.home() / ".local/zig/0.16.0/zig"))
NETLIST = FPGA / "build/vexgen/VexRiscv_VuD16Dyn8SxZmxT.v"
CART_WASM = ROOT / "site/carts/demo-racer.wasm"
TOOLS = [t for t in ("verilator", "riscv64-unknown-elf-gcc", "node") if shutil.which(t) is None]
PROG, LIN, DDR = 8 << 20, 16 << 20, 16 << 20  # the program above the snapshot's 8 MiB, inside LIN (VuMap's bound)
CART = 8 << 20
SRC = [FPGA / "tests/vu/block_top.py", FPGA / "tests/tb/vu_block_tb.cpp", FPGA / "soc/zm_vu.py", FPGA / "soc/zm_vu_regs.py",
       FPGA / "soc/zm_axi_share.py", NETLIST]  # fmt: skip


def _need() -> None:
    missing = TOOLS + [str(p) for p in (NETLIST, CART_WASM, Path(ZIG)) if not p.exists()]
    if missing:
        pytest.skip(f"needs {', '.join(missing)}")


def _tb() -> Path:
    exe = BUILD / "obj" / "vu_block_tb"
    if exe.exists() and exe.stat().st_mtime > max(p.stat().st_mtime for p in SRC):
        return exe
    BUILD.mkdir(parents=True, exist_ok=True)
    v = BUILD / "vu_block.v"
    files = subprocess.run(["uv", "run", "python", str(SRC[0]), str(v)], cwd=FPGA, check=True, capture_output=True,
                           text=True).stdout.split()  # fmt: skip
    cmd = ["verilator", "--cc", "--exe", "--build", "-j", "4", "-O2", "-Wno-fatal", "-Wno-lint", "-Wno-style",
           "--top-module", "vu_block", "--Mdir", str(BUILD / "obj"), "-o", "vu_block_tb", *files, str(SRC[1])]  # fmt: skip
    subprocess.run(cmd, check=True, capture_output=True)
    return exe


def _program(brk: str = "") -> tuple[bytes, int]:
    out = BUILD / f"serve{brk}"
    env = {**os.environ, "ZIG": ZIG, "SERVE": "1", "VU_BREAK": brk}
    subprocess.run([str(FPGA / "tests/vu/build.sh"), "-", str(out), "generic_rv32+m", "1"], check=True,
                   capture_output=True, env=env)  # fmt: skip
    elf = out / "racer_vu.elf"
    nm = subprocess.run(["riscv64-unknown-elf-nm", str(elf)], check=True, capture_output=True, text=True).stdout
    end = int(re.search(r"^([0-9a-f]+) . __vu_end$", nm, re.MULTILINE).group(1), 16)
    subprocess.run(["riscv64-unknown-elf-objcopy", "-O", "binary", str(elf), str(out / "prog.bin")], check=True)
    return (out / "prog.bin").read_bytes(), end - 0x40000000


def _snap(scenario: str) -> tuple[Path, int]:
    out = BUILD / f"snap_{scenario}"
    r = subprocess.run(["node", str(FPGA / "tests/vu/snap.mjs"), str(out), scenario], cwd=ROOT, capture_output=True,
                       text=True, check=True, timeout=600)  # fmt: skip
    return out, int(re.search(r"^JOB (\d+)$", r.stdout, re.MULTILINE).group(1))


def _answer(mem: bytes, job: int) -> tuple[object, ...]:
    w = struct.unpack_from("<21I", mem, job)
    err, lst, brk, n, nb = w[2], w[14], w[15], w[18], w[19]
    return err, n, nb, mem[job + 92 : job + 124], mem[lst : lst + 40 * n], mem[brk : brk + 2 * nb]


def _block(snap: Path, job: int, prog: bytes, psize: int) -> tuple[tuple[object, ...], list[int]]:
    run = snap / "block"
    run.mkdir(exist_ok=True)
    img = bytearray(DDR)
    pre = (snap / "pre.bin").read_bytes()
    img[: len(pre)] = pre
    img[PROG : PROG + len(prog)] = prog
    mv = memoryview(img)
    (run / "zm_ddr.init").write_text("".join(f"{int.from_bytes(mv[i : i + 8], 'little'):016x}\n" for i in range(0, DDR, 8)))
    r = subprocess.run([str(_tb()), hex(PROG), str(psize), hex(LIN), str(job), "2"], cwd=run, capture_output=True,
                       text=True, timeout=1800, check=False)  # fmt: skip
    assert r.returncode == 0, r.stdout[-400:]
    words = [w for w in (run / "vu_ddr.out").read_text().split() if not w.startswith("//")]
    mem = b"".join(int(w, 16).to_bytes(8, "little") for w in words[: CART // 8])
    return _answer(mem, job), [int(c) for c in re.findall(r"^DONE \d+ CYCLES (\d+)$", r.stdout, re.MULTILINE)]


@pytest.mark.parametrize("scenario", ["race", "city"])
def test_the_vu_block_answers_a_frame_as_the_cart_did(scenario: str) -> None:
    _need()
    snap, job = _snap(scenario)
    got, cycles = _block(snap, job, *_program())
    if got[0] == 2:
        pytest.skip("site/carts/demo-racer.wasm predates vujob.zig's layout: ./build.sh --fast")
    assert got == _answer((snap / "post.bin").read_bytes(), job)
    assert len(cycles) == 2 and cycles[1] < cycles[0], f"the warm job is the faster: {cycles}"


def test_the_shipped_program_answers_on_the_block() -> None:
    """apps/zig/assets/screens/racer/racervu.zvu, the file the cart's disk carries (tools/racer/vu_program.sh: Zig's
    own link): its header's footprint as PSIZE, its image at PROG, the race frame answered as the cart did."""
    _need()
    zvu = (ROOT / "apps/zig/assets/screens/racer/racervu.zvu").read_bytes()
    magic, image, footprint, _ = struct.unpack_from("<IIII", zvu, 0)
    assert magic == 0x50565A4D and image == len(zvu) - 16
    snap, job = _snap("race")
    got, _ = _block(snap, job, zvu[16:], footprint)
    if got[0] == 2:
        pytest.skip("racervu.zvu or the cart predates vujob.zig's layout: tools/racer/vu_program.sh, ./build.sh --fast")
    assert got == _answer((snap / "post.bin").read_bytes(), job)


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_mulsh_q15_on_the_block_is_caught() -> None:
    _need()
    snap, job = _snap("race")
    got, _ = _block(snap, job, *_program("mulsh"))
    assert got[3:] != _answer((snap / "post.bin").read_bytes(), job)[3:]
