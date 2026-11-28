"""tools/dcache_model.h + tools/dcache_trace.py (R85): the cheap D$ model the PEREGRINE D$ choice rests on.

The model is checked on patterns whose refill counts are known by construction (a sequential pass
over a table that fits / does not fit, two tables aliasing at the way size), and the cart.c patcher
must hook every load, memory.copy and the frame, or refuse.
"""

from __future__ import annotations

import re
import shutil
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
BUILD = FPGA / "build/tests/dcache_model"

import sys

sys.path.insert(0, str(FPGA / "tools"))
from dcache_trace import TraceError, traced_source

DRIVER = r"""
#include "dcache_model.h"
int main(int argc, char** argv) {
    int pat = atoi(argv[1]);
    for (int pass = 0; pass < 3; pass++) {
        dt_frame();
        if (pat == 0) for (uint32_t a = 0; a < 8192; a += 4) dt_load(a, 4);             /* 8 KiB, sequential */
        if (pat == 1) for (uint32_t a = 0; a < 65536; a += 4) dt_load(a, 4);            /* 64 KiB, sequential */
        if (pat == 2) for (uint32_t i = 0; i < 4096; i++) dt_load((i & 1) ? 0x4000u : 0u, 4); /* 2 lines, 16 KiB apart */
        if (pat == 3) dt_copy(30, 4);                                                      /* crosses a line */
    }
    dt_frame();
    return 0;
}
"""


def _run(pat: int, flush: int) -> dict[str, float]:
    if shutil.which("cc") is None:
        pytest.skip("needs a C compiler")
    BUILD.mkdir(parents=True, exist_ok=True)
    (BUILD / "drv.c").write_text(DRIVER)
    exe = BUILD / "drv"
    subprocess.run(["cc", "-O1", f"-I{FPGA / 'tools'}", str(BUILD / "drv.c"), "-o", str(exe)], check=True)
    env = {"ZM_DT_SKIP": "2", "ZM_DT_FLUSH": str(flush)}
    r = subprocess.run([str(exe), str(pat)], capture_output=True, text=True, env=env, check=True)
    return {g: float(v) for g, v in re.findall(r"^DT (\S+) refills/frame ([\d.]+)", r.stderr, re.MULTILINE)}


def test_an_8k_table_stays_resident_from_16k_up_and_thrashes_a_4k_cache() -> None:
    r = _run(0, flush=0)
    assert r["D4"] == 256 and r["D16w2"] == 0 and r["D64w4"] == 0


def test_a_64k_table_misses_far_less_in_the_64k_cache() -> None:
    # the victim way is random (DataCache's free-running allocator), so a table that fills every way
    # exactly loses some lines to its own refills: a cache that holds it misses far less, not never
    r = _run(1, flush=0)
    assert r["D4"] == 2048 and r["D16w2"] > 1900 and r["D64w4"] < r["D16w2"] / 2


def test_two_lines_aliasing_in_a_direct_mapped_cache_live_together_with_ways() -> None:
    r = _run(2, flush=0)
    assert r["D4"] == 4096 and r["D16w2"] == 0


def test_the_per_frame_flush_makes_every_frame_pay_its_first_touch() -> None:
    assert _run(0, flush=1)["D16w2"] == 256


def test_a_load_that_crosses_a_line_refills_both() -> None:
    assert _run(3, flush=1)["D4"] == 2


CART_C = """\
    t1 result;                                                                \\
  memmove(MEM_ADDR(dest, dest_addr, n), MEM_ADDR(src, src_addr, n), n);
void w2c_cart_frame(w2c_cart* instance, f32 var_p0) {
"""


def test_the_patcher_hooks_loads_copies_and_the_frame() -> None:
    out = traced_source(CART_C)
    assert "dt_load((uint32_t)addr, sizeof(t1));" in out and "dt_copy(" in out
    assert "{ dt_frame();" in out


def test_the_patcher_refuses_a_cart_c_it_does_not_recognise() -> None:
    with pytest.raises(TraceError, match="t1 result"):
        traced_source(CART_C.replace("t1 result;", "t1 res;"))
    with pytest.raises(TraceError, match="w2c_cart_frame"):
        traced_source(CART_C.replace("w2c_cart_frame", "w2c_cart_render"))
