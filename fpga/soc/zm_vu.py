"""VU1 on the board SoC (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md section 7): a BARD-class VexRiscv (vexgen
`VuD16Dyn8SxZmxT`: rv32im + ZM-X, 16 KB I$ and D$) that runs a cart's geometry jobs on the cart's own memory.

- **Its map** (`VuMap`): [0, LIN) is the cart's linear memory at the cart's offsets (so the pointers inside a job's
  structs are valid as they are), [PROG_WINDOW, + PSIZE) its program (image + bss + stack, which the CART loaded from
  its own disk into its memory at linear offset PROG: per cart, like a PS2 game's VU microcode), VU_REGS its registers
  (soc/zm_vu_regs.py). Anything else faults: the access is answered with 0 / dropped, FAULT latches its address and
  the VU is held in reset. A program window that does not lie inside [0, LIN) (PROG + PSIZE > LIN) is no window. The program is the cart's, so the fence is the cart's linear memory, never the 32 MiB
  window (BARD's image sits at +14 MiB).
- **Its memory port** is HP2, shared with CHISEL a transaction at a time with both in flight (soc/zm_axi_share.py),
  behind posted stores (soc/zm_hp_posted.py, 8 deep: blocking stores cost the VU +107 %).
- **Ordering**: the VU's stores to its registers (DONE) wait until its posted stores are in DDR (soc/zm_io_fence.py on
  its D-bus), so ZIGGY never sees a job answered before its list is in DDR, and CHISEL reads the list only after ZIGGY
  saw DONE. ZIGGY's kick (JOB) is an IO store, held by ZIGGY's own fence until the job's words are in DDR.
- **Reset** while CTRL.RUN is low, the glass holds the cart CPU, or the VU faulted.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

from litex.gen import LiteXModule
from litex.soc.integration.soc import SoCRegion
from litex.soc.interconnect import axi, wishbone
from migen import ClockSignal, If, Instance, Mux, ResetSignal, Signal

from gen import memmap as mm
from soc.zm_axi_share import AXIShare
from soc.zm_hp import WishboneHP, hp_interface
from soc.zm_io_fence import IOFence
from soc.zm_vu_regs import VuRegs

FPGA = Path(__file__).resolve().parent.parent
VU_CORE = FPGA / "build/vexgen/VexRiscv_VuD16Dyn8SxZmxT.v"  # make vexgen-vu
VU_WINDOW = 0x95000000  # ZIGGY's side: uncached (bit 31), outside the seal's windows, next to ASTRO_WINDOW 0x9400_0000
VU_WINDOW_BYTES = 0x1000
VU_REGS = 0x9F000000  # the VU's side (its D-bus): bit 31, an IO address to its D$
PROG_WINDOW = 0x40000000  # where the VU's program is linked (fpga/tests/vu/link.ld)
POSTED = 8

# LiteX platforms, SoCs and buses: untyped, their submodules and signals are attributes made at runtime.
Platform = Any
SoC = Any
Bus = Any


def _wb() -> wishbone.Interface:
    return wishbone.Interface(data_width=32, address_width=32, addressing="word")


def _core_ports(prefix: str, bus: Bus) -> dict[str, Any]:
    p = f"{prefix}Wishbone_"
    return {
        f"o_{p}CYC": bus.cyc, f"o_{p}STB": bus.stb, f"o_{p}WE": bus.we, f"o_{p}ADR": bus.adr[:30],
        f"o_{p}DAT_MOSI": bus.dat_w, f"o_{p}SEL": bus.sel, f"o_{p}CTI": bus.cti, f"o_{p}BTE": bus.bte,
        f"i_{p}ACK": bus.ack, f"i_{p}DAT_MISO": bus.dat_r, f"i_{p}ERR": 0,
    }  # fmt: skip


class VuMap(LiteXModule):
    """The VU's bus (`up`, word-addressed) onto `mem` (bus addresses of the cart's memory: `linbase` is the bus word
    address of its linear 0), `regs` (VU_REGS) or nothing (a fault). `lin`, `prog`, `psize`: VuRegs' bytes.
    REGISTERED: a beat's region and translated address (two compares and an add: 21 logic levels combinationally,
    -1.9 ns at 9 ns) are latched the cycle it appears and leave the next, so each beat costs one clock more; `mem.cyc`
    follows `up.cyc` so a refill stays one burst for the HP bridge.
    `break_` = "nofence": tests/test_vu_soc.py's mutant, the first region not bounded by LIN."""

    def __init__(self, up: Bus, mem: Bus, regs: Bus, linbase: Signal, lin: Signal, prog: Signal, psize: Signal,
                 break_: str = "") -> None:  # fmt: skip
        self.fault, self.fault_adr = Signal(), Signal(30)
        a = up.adr[:30]
        off = Signal(30)  # the word offset in the program window
        in_lin, in_prog, in_regs = Signal(), Signal(), Signal()
        prog_ok = Signal()  # the program window lies inside the cart's memory (registered: PROG + PSIZE <= LIN)
        self.sync += prog_ok.eq(prog + psize <= lin)
        self.comb += [
            off.eq(a - (PROG_WINDOW >> 2)),
            in_lin.eq(a < lin[2:]) if break_ != "nofence" else in_lin.eq(a[28:30] == 0),  # the mutant: the whole low GiB
            in_prog.eq((a[28:30] == PROG_WINDOW >> 30) & (off < psize[2:]) & prog_ok),
            in_regs.eq(a[18:30] == VU_REGS >> 20),
        ]
        busy, t_mem, t_regs, t_bad = Signal(), Signal(), Signal(), Signal()
        t_adr, t_we, t_sel, t_dat, t_cti, t_bte = Signal(30), Signal(), Signal(4), Signal(32), Signal(3), Signal(2)
        start = up.cyc & up.stb & ~busy & ~up.ack
        down_ack = Signal()
        self.comb += down_ack.eq(busy & ((t_mem & mem.ack) | (t_regs & regs.ack) | t_bad))
        self.sync += [
            If(start,
               busy.eq(1), t_mem.eq(in_lin | in_prog), t_regs.eq(in_regs), t_bad.eq(~(in_lin | in_prog | in_regs)),
               t_adr.eq(linbase + Mux(in_lin, a, prog[2:] + off)), t_we.eq(up.we), t_sel.eq(up.sel),
               t_dat.eq(up.dat_w), t_cti.eq(up.cti), t_bte.eq(up.bte)),
            If(down_ack, busy.eq(0)),
        ]  # fmt: skip
        for d, region in ((mem, t_mem), (regs, t_regs)):
            self.comb += [
                d.cyc.eq(up.cyc & region), d.stb.eq(busy & region), d.we.eq(t_we), d.sel.eq(t_sel),
                d.dat_w.eq(t_dat), d.cti.eq(t_cti), d.bte.eq(t_bte),
            ]  # fmt: skip
        self.comb += [
            mem.adr.eq(t_adr), regs.adr.eq(a),
            up.ack.eq(down_ack), up.dat_r.eq(Mux(t_regs, regs.dat_r, mem.dat_r)),
            self.fault.eq(down_ack & t_bad), self.fault_adr.eq(a),
        ]  # fmt: skip


class VU(LiteXModule):
    """The core, its fence, arbiter, map, register block and posted HP bridge; `cart` is VU_WINDOW's slave on ZIGGY's
    bus; `axi` the VU's AXI master (share_hp2 puts it beside CHISEL on HP2)."""

    def __init__(self, platform: Platform, vbase: Signal, enable: Signal | None = None, core: Path = VU_CORE) -> None:
        if not core.exists():
            raise FileNotFoundError(f"{core}: generate it with `make vexgen-vu`")
        self.cart, self.axi = _wb(), hp_interface()
        ibus, dbus, merged, mem, regs = _wb(), _wb(), _wb(), _wb(), _wb()
        self.bridge = WishboneHP(mem, self.axi, POSTED)
        self.fence = IOFence(dbus, self.bridge.idle)  # DONE after the VU's stores are in DDR
        linbase = Signal(30)  # the bus word address of the cart's linear 0: VBASE less HW_VIDEO_BASE, registered
        self.sync += linbase.eq((vbase - mm.HW_VIDEO_BASE)[2:])
        fault, fault_adr = Signal(), Signal(30)
        self.regs = VuRegs(self.cart, regs, fault, fault_adr)
        self.map = VuMap(merged, mem, regs, linbase, self.regs.lin, self.regs.prog, self.regs.psize)
        self.comb += [fault.eq(self.map.fault), fault_adr.eq(self.map.fault_adr)]
        self.arbiter = wishbone.Arbiter([ibus, self.fence.bus], merged)
        rst = ResetSignal("sys") | ~self.regs.run | self.regs.faulted | (~enable if enable is not None else 0)
        self.specials += Instance(
            "ZmVu_VexRiscv", i_clk=ClockSignal("sys"), i_reset=rst, i_externalResetVector=PROG_WINDOW,
            i_timerInterrupt=0, i_softwareInterrupt=0, i_externalInterruptArray=0, i_dTcm_read_data=0,
            **_core_ports("iBus", ibus), **_core_ports("dBus", dbus),
        )  # fmt: skip
        platform.add_source(str(core))


def share_hp2(soc: SoC, blit_axi: axi.AXIInterface, hp2: axi.AXIInterface) -> None:
    """CHISEL's AXI master and the VU's onto HP2, a transaction at a time each with both in flight (soc/zm_axi_share.py:
    LiteX's AXIArbiter starved the VU for a whole fill, tests/test_axi_share.py)."""
    soc.vu_hp2 = AXIShare([blit_axi, soc.zm_vu.axi], hp2)


def add_vu(soc: SoC, platform: Platform, core: Path = VU_CORE) -> axi.AXIInterface:
    """VU1 on the SoC (SocParams.vu1): its window on ZIGGY's bus; returns its AXI master for share_hp2."""
    enable = soc.glass.cpu_run if hasattr(soc, "glass") else None
    soc.zm_vu = VU(platform, soc.video.vbase.storage, enable, core)
    soc.bus.add_slave("zm_vu", soc.zm_vu.cart, SoCRegion(origin=VU_WINDOW, size=VU_WINDOW_BYTES, cached=False))
    return soc.zm_vu.axi
