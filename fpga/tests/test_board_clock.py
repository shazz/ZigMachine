"""The board firmware's sys clock (cycles/bclock.h, R85): which N of sys = 1000/N MHz a measured
pair of frames names, what it refuses, and env.hostMicros' arithmetic at that N. The header is
compiled for the host; its constants are checked against the RTL and glass.

ZM_RTL_BREAK=1 runs the break tests: each rule broken in a copy of the header must fail the test.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
# A break test runs this file again on a mutated copy (ZM_BCLOCK_HDR_DIR), built in its own directory.
MUTANT = os.environ.get("ZM_BCLOCK_HDR_DIR")
HDR = Path(MUTANT) / "bclock.h" if MUTANT else FPGA / "cycles/bclock.h"
BUILD = FPGA / "build/tests/bclock"
FRAME_PIX = 1056 * 628  # 800x600 at 60 Hz, 40 MHz
VCO_HZ = 1_000_000_000

DRIVER = r"""
#include <stdio.h>
#include <stdlib.h>
#include "bclock.h"
int main(int argc, char** argv) {
    if (argv[1][0] == 'd') printf("%u\n", bclock_divider((uint32_t)strtoul(argv[2], 0, 10), (uint32_t)strtoul(argv[3], 0, 10)));
    else if (argv[1][0] == 'k') printf("%u\n", bclock_mhz10((uint32_t)strtoul(argv[2], 0, 10)));
    else printf("%u\n", bclock_micros(strtoull(argv[2], 0, 10), (uint32_t)strtoul(argv[3], 0, 10)));
    return argv[1][0] != 'k' && argc < 4;
}
"""


def _build(hdr_dir: Path) -> Path:
    (hdr_dir / "main.c").write_text(DRIVER)
    exe = hdr_dir / "bclock_test"
    subprocess.run(
        ["cc", "-std=c11", "-O1", "-Wall", "-Werror", f"-I{hdr_dir}", str(hdr_dir / "main.c"), "-o", str(exe)],
        check=True,
    )
    return exe


def _tree(work: Path, text: str | None = None) -> Path:
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    (work / "bclock.h").write_text(text if text is not None else HDR.read_text())
    return work


@pytest.fixture(scope="module")
def exe() -> Path:
    return _build(_tree(Path(MUTANT) / "run" if MUTANT else BUILD / "ok"))


def _ask(exe: Path, *args: object) -> int:
    out = subprocess.run([str(exe), *map(str, args)], capture_output=True, text=True, check=True, timeout=10)
    return int(out.stdout)


def _frames(n: int, frames: int = 2) -> int:
    """sys cycles in `frames` frames at VCO / n (pix = VCO / 25)."""
    return frames * FRAME_PIX * 25 // n


@pytest.mark.parametrize("n", [5, 8, 9, 10, 12, 20])
def test_two_frames_name_the_pll_divider(exe: Path, n: int) -> None:
    assert _ask(exe, "d", _frames(n), 2) == n


@pytest.mark.parametrize("jitter", [-400, -40, 40, 400])
def test_the_edges_jitter_does_not_move_n(exe: Path, jitter: int) -> None:
    assert _ask(exe, "d", _frames(9) + jitter, 2) == 9
    assert _ask(exe, "d", _frames(10) + jitter, 2) == 10


@pytest.mark.parametrize(
    "cycles",
    [0, 2 * FRAME_PIX * 2, 2 * FRAME_PIX * 80 // 40, _frames(10) * 1005 // 1000, _frames(4), _frames(21)],
    ids=["zero", "pix_rate", "80mhz_off_grid", "half_percent_off", "above_200mhz", "below_50mhz"],
)
def test_a_clock_off_the_grid_is_refused_not_rounded(exe: Path, cycles: int) -> None:
    assert _ask(exe, "d", cycles, 2) == 0


def test_no_frames_is_refused(exe: Path) -> None:
    assert _ask(exe, "d", _frames(10), 0) == 0


@pytest.mark.parametrize("cycles", [0, 99, 100, 1_657_920, 4_294_967_295, 123_456_789_012])
def test_at_100_mhz_micros_are_cycles_over_100_as_before(exe: Path, cycles: int) -> None:
    assert _ask(exe, "m", cycles, 10) == (cycles // 100) % 2**32


@pytest.mark.parametrize(("n", "cycles"), [(9, VCO_HZ // 9), (8, 125_000_000), (9, 3 * 2**40)])
def test_micros_are_exact_at_any_divider_and_wrap_like_a_u32(exe: Path, n: int, cycles: int) -> None:
    assert _ask(exe, "m", cycles, n) == (cycles * n // 1000) % 2**32
    if cycles == VCO_HZ // 9:
        assert _ask(exe, "m", cycles, n) == 999_999  # one second of 111.1 MHz, less a fraction of a us


def _c(name: str) -> int:
    m = re.search(rf"^#define {name} (0x[0-9A-Fa-f]+|\d+)u", HDR.read_text(), re.MULTILINE)
    assert m, name
    return int(m.group(1), 0)


def test_the_header_agrees_with_the_rtl_the_pll_and_glass() -> None:
    vt = (FPGA / "rtl/video/zm_vtiming.v").read_text()
    assert "// 1056" in vt and "// 628" in vt
    assert _c("BCLOCK_FRAME_PIX") == FRAME_PIX
    assert VCO_HZ // _c("BCLOCK_PIX_N") == 40_000_000  # soc/zigmachine_soc.py PIX_CLK
    assert "pub const SYSCLK_VCO_KHZ: u32 = 1_000_000;" in (FPGA / "glass/src/map_cart.zig").read_text()


def _blocks() -> dict[str, tuple[int, int]]:
    """Every window-top block with a known size: name -> (FROM_TOP, bytes), from gen/ (map_cart.zig, map.zig)."""
    import runpy

    v = {**runpy.run_path(str(FPGA / "gen/glass_cart.py")), **runpy.run_path(str(FPGA / "gen/glass_map.py"))}
    sizes = {"CART_REQ": 4 * v["CART_REQ_HEAD_WORDS"] + v["CART_REQ_NAME_MAX"], "MB": 4 * 64}
    out = {}
    for k, top in v.items():
        if k.endswith("_FROM_TOP") and isinstance(top, int):
            name = k[: -len("_FROM_TOP")]
            words = v.get(f"{name}_WORDS")
            out[name] = (top, sizes.get(name, 4 * words if isinstance(words, int) else 4))
    out["MB"] = (0x100, 4 * 64)  # cycles/bmailbox.h: the debug page, the window's last 256 bytes
    return out


def test_the_clock_word_shares_no_byte_with_another_block() -> None:
    top, size = _blocks()["SYSCLK"]
    mine = set(range(top - size + 1, top + 1))
    for name, (t, n) in _blocks().items():
        if name != "SYSCLK":
            assert not mine & set(range(t - n + 1, t + 1)), name


MUTANTS = [
    ("no_tolerance", "return err * 1000u <= num * BCLOCK_TOL_PM ? (uint32_t)n : 0;", "return (uint32_t)n;"),
    ("no_range", "if (n < BCLOCK_N_MIN || n > BCLOCK_N_MAX) return 0;", ""),
    ("truncating", "uint64_t n = (num + cycles / 2) / cycles;", "uint64_t n = num / cycles;"),
    ("micros_100", "(uint32_t)(cycles * n / 1000u)", "(uint32_t)(cycles / 100u)"),
    ("wrong_pix", "#define BCLOCK_PIX_N 25u", "#define BCLOCK_PIX_N 20u"),
]


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
@pytest.mark.parametrize(("name", "old", "new"), MUTANTS, ids=[m[0] for m in MUTANTS])
def test_a_broken_clock_rule_is_caught(name: str, old: str, new: str) -> None:
    text = HDR.read_text()
    assert text.count(old) == 1, f"{name}: the text to break is not unique"
    work = _tree(BUILD / "mutants" / name, text.replace(old, new))
    (work / "bclock.h").write_text(text.replace(old, new))
    env = {**os.environ, "ZM_RTL_BREAK": "0"}
    me = subprocess.run(
        ["uv", "run", "pytest", "-q", "-x", __file__, "-k", "not broken_clock_rule", "-p", "no:cacheprovider"],
        cwd=FPGA, env={**env, "ZM_BCLOCK_HDR_DIR": str(work)}, capture_output=True, text=True, timeout=300, check=False,
    )  # fmt: skip
    assert me.returncode != 0, f"{name} went unnoticed:\n{me.stdout[-2000:]}"


@pytest.mark.parametrize(("n", "mhz10"), [(9, 1111), (10, 1000), (8, 1250), (20, 500), (0, 0)])
def test_the_post_banner_clock_is_the_vco_over_n(exe: Path, n: int, mhz10: int) -> None:
    """KOS's POST banner (rom/kos/banner.zig) shows sys as MHz x 10 = VCO / N, truncated; 0 (no N): none."""
    assert _ask(exe, "k", n) == mhz10
