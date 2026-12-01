"""VU1's block size and timing (docs/hardware/studies/PEREGRINE_VU.md section 7): soc/zm_vu.py's VU (the core, its IO
fence, the I/D arbiter, the map, the register block, the posted HP bridge) and the HP2 share with CHISEL (soc/zm_axi_share.py),
written as one Verilog top with its buses as ports (CHISEL's AXI master, the HP2 side, ZIGGY's window, VBASE), then
Vivado out of context (tools/vivado_ooc.sh), on PEREGRINE's part.

    ZM_PART=xc7z020clg400-1 PERIOD=9 IMPL=1 CLOCK=sys_clk uv run python tools/vu_ooc.py [--out build/ooc111_vu_block]
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path
from typing import Any

from migen import Module, Signal
from migen.fhdl.verilog import convert

FPGA = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(FPGA))
from soc.zm_axi_share import AXIShare
from soc.zm_hp import hp_interface
from soc.zm_vu import VU, VU_CORE


class Sources:
    """The `platform` the VU adds its Verilog to."""

    def __init__(self) -> None:
        self.files: list[str] = []

    def add_source(self, path: str) -> None:
        self.files.append(path)


def _signals(iface: Any) -> set[Any]:  # Any: a LiteX bus record (Wishbone) or an AXIInterface
    if hasattr(iface, "flatten"):
        return set(iface.flatten())
    return {s for ch in ("aw", "w", "b", "ar", "r") for s in getattr(iface, ch).flatten()}


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", type=Path, default=FPGA / "build/ooc111_vu_block")
    ap.add_argument("--core", type=Path, default=VU_CORE, help="the VU's netlist (make vexgen-vu)")
    a = ap.parse_args()
    a.out = a.out.resolve()
    a.out.mkdir(parents=True, exist_ok=True)
    src, top = Sources(), Module()
    vbase = Signal(32)
    blit, hp2 = hp_interface(), hp_interface()
    top.submodules.vu = vu = VU(src, vbase, core=a.core.resolve())
    top.submodules.arb = AXIShare([blit, vu.axi], hp2)
    ios = _signals(blit) | _signals(hp2) | _signals(vu.cart) | {vbase}
    (a.out / "zm_vu_top.v").write_text(str(convert(top, ios=ios, name="zm_vu_top")))
    files = [str(a.out / "zm_vu_top.v"), *src.files]
    subprocess.run([str(FPGA / "tools/vivado_ooc.sh"), "zm_vu_top", str(a.out), "", *files], check=True)


if __name__ == "__main__":
    main()
