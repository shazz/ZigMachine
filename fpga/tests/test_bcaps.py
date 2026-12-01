"""The capability word the board's firmware declares (cycles/bcaps_word.h, docs/hardware/ABI_RULES.md §5).

ziggy_f64 (machine/sdk/caps.zig bit 7) reads 1 only from a PEREGRINE ZM_FPU=2 image (-march=rv32imfd) on
the RV32D core; KESTREL's images (soft-float and ZM_FPU=1) clear it. fresco_blend (bit 10) reads 1 only when
the compositor answered the boot probe (cycles/bcaps.c), whatever the image: each flavour REPORTs the word
for a compositor without, then with, the blend modes. Each flavour is compiled with its
image's flags and run on the cart core (tests/tb/dcache_tb.cpp), the word REPORTed from a machine that says
every unit. vu1 (bit 9) reads 1 only from an image built ZM_VU=1. ZM_RTL_BREAK=1: a declaration that keeps every
bit must fail the KESTREL check, and so must one that declares vu1 in every image.
"""

import os
import re
import subprocess
from pathlib import Path

import pytest
from test_f64 import BUILD, D_CORES, FPGA, PLAIN, SRC, _run, _tb

CAPS_ZIG = FPGA.parent / "machine/sdk/caps.zig"
FLAVOURS = {  # image -> (its -march/-mabi, the core it runs on, the word it must declare)
    "kestrel_soft": (["-march=rv32im_zicsr", "-mabi=ilp32"], PLAIN, [0x17F, 0x57F]),
    "kestrel_fpu": (["-march=rv32imf_zicsr", "-mabi=ilp32f"], PLAIN, [0x17F, 0x57F]),
    "peregrine_f64": (["-march=rv32imfd_zicsr", "-mabi=ilp32f"], None, [0x1FF, 0x5FF]),
    # an image for a bitstream with VU1 (ZM_VU=1, cycles/bvu.c): vu1 (bit 9) declared, which no machine's default has
    "peregrine_vu": (["-march=rv32imf_zicsr", "-mabi=ilp32f", "-DZM_VU"], PLAIN, [0x37F, 0x77F]),
}


def _caps_elf(name: str, arch: list[str], inc: Path) -> Path:
    elf = BUILD / f"caps_{name}.elf"
    BUILD.mkdir(parents=True, exist_ok=True)
    cmd = ["riscv64-unknown-elf-gcc", *arch, "-O2", "-nostdlib", "-ffreestanding", f"-I{inc}", "-T", str(SRC / "link.ld")]
    cmd += [str(FPGA / "tests/zmx/start.S"), str(SRC / "caps.c"), "-Wl,--no-warn-rwx-segments", "-o", str(elf)]
    subprocess.run(cmd, check=True, capture_output=True)
    return elf


def test_the_firmware_bits_are_caps_zig_s() -> None:
    for name, bit in (("ziggy_f64", "7"), ("fresco_blend", "10"), ("vu1", "9")):
        zig = re.search(rf"^\s*{name} = (\d+),$", CAPS_ZIG.read_text(), re.MULTILINE)
        c = re.search(rf"#define BCAPS_{name.upper()} (\d+)u", (FPGA / "cycles/bcaps_word.h").read_text())
        assert zig and c and zig.group(1) == c.group(1) == bit


@pytest.mark.parametrize("flavour", list(FLAVOURS))
def test_each_image_declares_ziggy_f64_only_on_d(flavour: str) -> None:
    arch, core, want = FLAVOURS[flavour]
    core = core or (D_CORES[0] if D_CORES else "(no FpuD netlist)")
    code, rep, out = _run(_tb(core), _caps_elf(flavour, arch, FPGA / "cycles"))
    assert code == 0 and rep == want, f"{flavour}: declared {rep}, expected {want}\n{out}"


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_declaration_keeping_every_bit_is_caught() -> None:
    work = BUILD / "caps_mutant"
    work.mkdir(parents=True, exist_ok=True)
    text = (FPGA / "cycles/bcaps_word.h").read_text()
    old = "return word & ~(1u << BCAPS_ZIGGY_F64);"
    assert text.count(old) == 1
    (work / "bcaps_word.h").write_text(text.replace(old, "return word;"))
    arch, core, want = FLAVOURS["kestrel_fpu"]
    _, rep, _ = _run(_tb(core), _caps_elf("mutant", arch, work))
    assert rep != want, "a firmware claiming ziggy_f64 on KESTREL went unnoticed"


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_declaration_ignoring_the_blend_probe_is_caught() -> None:
    work = BUILD / "caps_blend_mutant"
    work.mkdir(parents=True, exist_ok=True)
    text = (FPGA / "cycles/bcaps_word.h").read_text()
    old = "return hw & BCAPS_HW_BLEND ? word : word & ~(1u << BCAPS_FRESCO_BLEND);"
    assert text.count(old) == 1
    (work / "bcaps_word.h").write_text(text.replace(old, "return word;"))
    arch, core, want = FLAVOURS["kestrel_fpu"]
    _, rep, _ = _run(_tb(core), _caps_elf("blend_mutant", arch, work))
    assert rep != want, "a firmware claiming fresco_blend on a compositor without it went unnoticed"


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_declaration_claiming_vu1_everywhere_is_caught() -> None:
    work = BUILD / "caps_vu_mutant"
    work.mkdir(parents=True, exist_ok=True)
    text = (FPGA / "cycles/bcaps_word.h").read_text()
    old = "return word & ~(1u << BCAPS_VU1);"
    assert text.count(old) == 1
    (work / "bcaps_word.h").write_text(text.replace(old, "return word | (1u << BCAPS_VU1);"))
    arch, core, want = FLAVOURS["kestrel_fpu"]
    _, rep, _ = _run(_tb(core), _caps_elf("vu_mutant", arch, work))
    assert rep != want, "a firmware claiming vu1 on a bitstream without it went unnoticed"
