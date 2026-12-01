"""The board firmware's VU1 checks (cycles/bvu.h, env.hostVuJob, R85 phase C), compiled natively.

OPEN refuses a program window that does not lie inside the cart's memory (PROG + footprint <= LIN, word aligned, not
at 0, nothing wrapping: soc/zm_vu.py's map refuses it too), and KICK a job outside it. ZM_RTL_BREAK=1: a window check
that forgets the end (prog <= lin only) must be caught.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
BUILD = FPGA / "build" / "tests" / "bvu"
CC = shutil.which("cc") or shutil.which("gcc")
LIN = 8 << 20
# (prog, footprint, ok?) and (job, ok?), each against LIN
WINDOWS = [(0x700000, 0x20000, 1), (LIN - 0x20000, 0x20000, 1), (LIN - 0x1FFFC, 0x20000, 0), (0, 0x20000, 0),
           (0x700002, 0x20000, 0), (0x700000, 8, 0), (0x700000, LIN + 4, 0), (0xFFFFFFFC, 0x20000, 0)]  # fmt: skip
JOBS = [(0x3C28F0, 1), (0, 0), (0x3C28F2, 0), (LIN, 0), (LIN - 4, 1)]

MAIN = """#include <stdio.h>
#include "bvu.h"
int main(void) {
    unsigned w[][2] = {%s}; unsigned j[] = {%s};
    for (unsigned i = 0; i < sizeof w / sizeof w[0]; i++) printf("W %%d\\n", bvu_window_ok(w[i][0], w[i][1], %du));
    for (unsigned i = 0; i < sizeof j / sizeof j[0]; i++) printf("J %%d\\n", bvu_job_ok(j[i], %du));
    return 0;
}
"""


def _run(header_dir: Path) -> list[int]:
    if CC is None:
        pytest.skip("needs a C compiler")
    BUILD.mkdir(parents=True, exist_ok=True)
    src = BUILD / "main.c"
    w = ", ".join(f"{{{p}u, {f}u}}" for p, f, _ in WINDOWS)
    j = ", ".join(f"{a}u" for a, _ in JOBS)
    src.write_text(MAIN % (w, j, LIN, LIN))
    exe = BUILD / f"bvu_{header_dir.name}"
    subprocess.run([CC, "-O1", f"-I{header_dir}", str(src), "-o", str(exe)], check=True, capture_output=True)
    out = subprocess.run([str(exe)], check=True, capture_output=True, text=True).stdout.split("\n")
    return [int(line.split()[1]) for line in out if line]


def test_open_and_kick_refuse_what_lies_outside_the_carts_memory() -> None:
    assert _run(FPGA / "cycles") == [ok for _, _, ok in WINDOWS] + [ok for _, ok in JOBS]


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_a_window_check_without_its_end_is_caught() -> None:
    work = BUILD / "mutant"
    work.mkdir(parents=True, exist_ok=True)
    text = (FPGA / "cycles/bvu.h").read_text()
    old = "footprint <= lin && prog <= lin - footprint"
    assert text.count(old) == 1
    (work / "bvu.h").write_text(text.replace(old, "prog <= lin"))
    assert _run(work) != [ok for _, _, ok in WINDOWS] + [ok for _, ok in JOBS]
