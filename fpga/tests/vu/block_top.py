"""The VU block's Verilator top (tests/test_vu_block.py): soc/zm_vu.py's VU with its core, the HP2 share
(soc/zm_axi_share.py, CHISEL's side idle) and the DDR model (soc/zm_simaxi.py, 16 MiB, loaded from zm_ddr.init) in one
module whose ports are ZIGGY's VU_WINDOW (Wishbone), the clock, the reset and `dump` (a rising edge writes the DDR model
to vu_ddr.out with $writememh). The cart's linear 0 is DDR offset 0 (VBASE = CPU_BASE + HW_VIDEO_BASE).

    uv run python tests/vu/block_top.py <out.v> [<core.v>]   # prints the Verilog files to give Verilator
"""

from __future__ import annotations

import sys
from pathlib import Path

from migen import Module, Signal
from migen.fhdl.verilog import convert

FPGA = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(FPGA))
from gen import memmap as mm  # noqa: E402
from soc.zm_axi_share import AXIShare  # noqa: E402
from soc.zm_hp import CPU_BASE, hp_interface  # noqa: E402
from soc.zm_simaxi import ZMSimAXIRAM  # noqa: E402
from soc.zm_vu import VU, VU_CORE  # noqa: E402

DDR_BYTES = 16 << 20


class _Sources:
    def __init__(self) -> None:
        self.files: list[str] = []

    def add_source(self, path: str) -> None:
        self.files.append(path)


def main() -> None:
    out, core = Path(sys.argv[1]), Path(sys.argv[2]) if len(sys.argv) > 2 else VU_CORE
    src, top = _Sources(), Module()
    vbase = Signal(32, reset=CPU_BASE + mm.HW_VIDEO_BASE)
    blit, port = hp_interface(), hp_interface()
    top.submodules.vu = vu = VU(src, vbase, core=core.resolve())
    top.submodules.share = AXIShare([blit, vu.axi], port)
    top.submodules.ddr = ZMSimAXIRAM(DDR_BYTES, [port], latency=24, wr32=True, reads=4)
    ios = set(vu.cart.flatten())
    text = convert(top, ios=ios, name="vu_block").main_source  # the DDR's init file is the test's, not this one
    text = text.replace("module vu_block(", "module vu_block(\n\tinput wire dump,", 1)
    end = text.rindex("endmodule")
    text = text[:end] + 'always @(posedge sys_clk) if (dump) $writememh("vu_ddr.out", zm_ddr);\n' + text[end:]
    out.write_text(text)
    print(" ".join([str(out), *src.files]))


if __name__ == "__main__":
    main()
