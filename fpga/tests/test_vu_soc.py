"""VU1's SoC block (soc/zm_vu.py, zm_vu_regs.py; R85 phase C) in Migen's simulator, without the core: the VU's bus
driven directly, through its IO fence and its map onto the posted HP bridge and a DDR model, and ZIGGY's window.

- the map: the VU's [0, LIN) is the cart's linear memory at the cart's offsets, its program window is the cart's
  memory at PROG; anything else faults (answered, nothing written, FAULT latched, the VU held in reset);
- the registers: a kick (JOB) counts HEAD up and shows the job to the VU; the VU's DONE reaches ZIGGY;
- the ordering: when ZIGGY sees DONE move, every store the VU made before it is in DDR (the IO fence on its D-bus).
ZM_RTL_BREAK=1: a map without the fence and a D-bus without the IO fence must each be caught.
"""

from __future__ import annotations

import os

import pytest
from litex.soc.interconnect import wishbone
from migen import If, Module, Mux, Signal, run_simulation
from test_hp_posted import LATENCY, SIZE, SLOW, Sim, ddr_word

from soc.zm_hp import CPU_BASE, WishboneHP, hp_interface
from soc.zm_io_fence import IOFence
from soc.zm_simaxi import ZMSimAXIRAM
from soc.zm_vu import PROG_WINDOW, VU_REGS, VuMap
from soc.zm_vu_regs import CTRL, DONE, FAULT, HEAD, JOB, LIN, PROG, PSIZE, VuRegs

LINBASE = CPU_BASE + 0x1000  # the bus address of the cart's linear 0 in this bench
LIN_BYTES, PROG_OFF, PSIZE_BYTES = 0x4000, 0x2000, 0x1000
BREAK = os.environ.get("ZM_RTL_BREAK") == "1"


def _wb() -> wishbone.Interface:
    return wishbone.Interface(data_width=32, address_width=32, addressing="word")


class Bench(Module):
    def __init__(self, map_break: str = "", fence_break: str = "") -> None:
        self.vu, self.cart, mem, regs = _wb(), _wb(), _wb(), _wb()
        hp, ddr = hp_interface(), hp_interface()
        self.submodules.bridge = WishboneHP(mem, hp, 8)
        self.submodules.fence = IOFence(self.vu, self.bridge.idle, fence_break)
        fault, fadr = Signal(), Signal(30)
        self.submodules.regs = VuRegs(self.cart, regs, fault, fadr)
        linbase = Signal(30, reset=LINBASE >> 2)
        self.submodules.map = VuMap(self.fence.bus, mem, regs, linbase, self.regs.lin, self.regs.prog, self.regs.psize,
                                    map_break)  # fmt: skip
        self.comb += [fault.eq(self.map.fault), fadr.eq(self.map.fault_adr)]
        self.submodules.ram = ZMSimAXIRAM(SIZE, [ddr], latency=LATENCY, wr32=True)
        self.ars = Signal(16)  # AR handshakes: a refill must stay one burst through the registered map
        self.sync += If(hp.ar.valid & hp.ar.ready, self.ars.eq(self.ars + 1))
        tick, slot = Signal(max=SLOW), Signal()  # a slow write channel: the VU's stores back up in the buffer
        self.sync += tick.eq(Mux(tick == SLOW - 1, 0, tick + 1))
        self.comb += [
            slot.eq(tick == 0), hp.connect(ddr),
            ddr.aw.valid.eq(hp.aw.valid & slot), hp.aw.ready.eq(ddr.aw.ready & slot),
            ddr.w.valid.eq(hp.w.valid & slot), hp.w.ready.eq(ddr.w.ready & slot),
        ]  # fmt: skip


def _beat(bus: wishbone.Interface, addr: int, value: int | None = None, cti: int = 0) -> Sim:
    yield bus.adr.eq(addr >> 2)
    yield bus.cti.eq(cti)
    yield bus.we.eq(value is not None)
    yield bus.dat_w.eq(value or 0)
    yield bus.sel.eq(0xF)
    yield bus.cyc.eq(1)
    yield bus.stb.eq(1)
    yield
    while not (yield bus.ack):
        yield
    data = yield bus.dat_r
    yield bus.cyc.eq(0)
    yield bus.stb.eq(0)
    yield
    return data


def _setup(b: Bench) -> Sim:
    for word, v in ((PROG, PROG_OFF), (PSIZE, PSIZE_BYTES), (LIN, LIN_BYTES), (CTRL, 1)):
        yield from _beat(b.cart, 0x95000000 + 4 * word, v)


class _Ram:  # ddr_word() wants an object with `.ram`
    def __init__(self, b: Bench) -> None:
        self.ram = b.ram


def _run(b: Bench, *gens: Sim) -> None:
    run_simulation(b, list(gens))


def test_the_vu_sees_the_carts_memory_at_its_offsets_and_its_program_at_prog() -> None:
    b, got = Bench(), {}

    def vu() -> Sim:
        yield from _setup(b)
        yield from _beat(b.vu, 0x100, 0x11111111)
        yield from _beat(b.vu, PROG_WINDOW + 0x40, 0x22222222)
        got["back"] = yield from _beat(b.vu, 0x100)
        for _ in range(200):
            yield
        got["lin"] = yield from ddr_word(_Ram(b), LINBASE + 0x100)
        got["prog"] = yield from ddr_word(_Ram(b), LINBASE + PROG_OFF + 0x40)

    _run(b, vu())
    assert got == {"back": 0x11111111, "lin": 0x11111111, "prog": 0x22222222}


def test_a_refill_burst_through_the_registered_map_is_one_axi_burst() -> None:
    """VexRiscv's line refill (8 beats, cti 010 ... 111) crosses VuMap's register a beat at a time; the bridge must still
    see one burst (one AR of the line), and the words must be the line's."""
    b, got = Bench(), {"data": []}
    line = 0x400

    def vu() -> Sim:
        yield from _setup(b)
        for i in range(8):
            yield from _beat(b.vu, line + 4 * i, 0xD00 + i)
        for _ in range(300):  # the stores drain (a read waits for them anyway)
            yield
        before = yield b.ars
        for i in range(8):
            got["data"].append((yield from _beat(b.vu, line + 4 * i, cti=0b111 if i == 7 else 0b010)))
        got["ars"] = (yield b.ars) - before

    _run(b, vu())
    assert got == {"data": [0xD00 + i for i in range(8)], "ars": 1}


def _fault_run(map_break: str = "") -> dict[str, int]:
    b, got = Bench(map_break), {}

    def vu() -> Sim:
        yield from _setup(b)
        yield from _beat(b.vu, LIN_BYTES + 0x10, 0x33333333)  # past the cart's memory (BARD's image would be there)
        for _ in range(200):
            yield
        got["ddr"] = yield from ddr_word(_Ram(b), LINBASE + LIN_BYTES + 0x10)
        got["fault"] = yield from _beat(b.cart, 0x95000000 + 4 * FAULT)
        got["held"] = yield b.regs.faulted

    _run(b, vu())
    return got


def test_an_access_outside_both_windows_faults_writes_nothing_and_holds_the_vu() -> None:
    got = _fault_run()
    assert got["ddr"] == 0 and got["held"] == 1
    assert got["fault"] == (1 << 31) | ((LIN_BYTES + 0x10) >> 2)


def test_a_program_window_past_the_carts_memory_is_no_window() -> None:
    b, got = Bench(), {}

    def vu() -> Sim:
        for word, v in ((PROG, LIN_BYTES - 0x800), (PSIZE, PSIZE_BYTES), (LIN, LIN_BYTES), (CTRL, 1)):
            yield from _beat(b.cart, 0x95000000 + 4 * word, v)
        yield
        yield from _beat(b.vu, PROG_WINDOW + 0x10, 0x44444444)  # inside PSIZE, but PROG + PSIZE > LIN
        got["held"] = yield b.regs.faulted

    _run(b, vu())
    assert got["held"] == 1


def test_a_kick_shows_the_job_to_the_vu_and_its_done_store_waits_for_its_stores() -> None:
    b, got = Bench(), {"stale": []}
    addrs = [0x200 + 4 * i for i in range(10)]

    def vu() -> Sim:
        yield from _setup(b)
        yield from _beat(b.cart, 0x95000000 + 4 * JOB, 0x1234)
        got["job"] = yield from _beat(b.vu, VU_REGS + 4 * JOB)
        got["head"] = yield from _beat(b.vu, VU_REGS + 4 * HEAD)
        got["kicked"] = 1  # ZIGGY's bus is free: it may poll now
        for i, a in enumerate(addrs):
            yield from _beat(b.vu, a, 0xA00 + i)
        yield from _beat(b.vu, VU_REGS + 4 * DONE, 1)

    def ziggy() -> Sim:  # polls DONE, then reads the VU's words straight from DDR (CHISEL reading the list)
        while "kicked" not in got:
            yield
        for _ in range(3000):
            done = yield from _beat(b.cart, 0x95000000 + 4 * DONE)
            if done == 1:
                for i, a in enumerate(addrs):
                    w = yield from ddr_word(_Ram(b), LINBASE + a)
                    if w != 0xA00 + i:
                        got["stale"].append(i)
                got["seen"] = 1
                return

    _run(b, vu(), ziggy())
    assert got["job"] == 0x1234 and got["head"] == 1 and got.get("seen") == 1
    assert got["stale"] == [], f"ZIGGY saw DONE before stores {got['stale']} were in DDR"


@pytest.mark.skipif(not BREAK, reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_a_map_without_its_fence_is_caught() -> None:
    assert _fault_run("nofence")["ddr"] == 0x33333333


@pytest.mark.skipif(not BREAK, reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_done_without_the_io_fence_is_caught() -> None:
    b, stale = Bench(fence_break="nofence"), []
    addrs = [0x200 + 4 * i for i in range(10)]

    def vu() -> Sim:
        yield from _setup(b)
        for i, a in enumerate(addrs):
            yield from _beat(b.vu, a, 0xA00 + i)
        yield from _beat(b.vu, VU_REGS + 4 * DONE, 1)
        for i, a in enumerate(addrs):  # the moment DONE is visible: what the list's reader would get
            if (yield from ddr_word(_Ram(b), LINBASE + a)) != 0xA00 + i:
                stale.append(i)

    _run(b, vu())
    assert stale, "with no IO fence the DONE store overtook the VU's posted stores, and nothing noticed"
