"""Two AXI masters on one HP port (soc/zm_axi_share.py, R85 phase C: CHISEL and VU1 on HP2), in Migen's simulator.

A CHISEL-like streamer keeps single-beat reads and writes in flight back to back (zm_blit_hp.py's pattern) while the
VU's posted bridge (soc/zm_hp.py, posted 8) stores and loads. With LiteX's AXIArbiter (a channel changes hands only
when its master has nothing outstanding) the VU starves while the stream runs; with AXIShare its accesses complete
within a bound, its data is right, and the stream keeps going. ZM_RTL_BREAK=1: AXIShare with its R routing taken from
the master that issued LAST (not the order FIFO) must be caught (a beat answered to the wrong master).
"""

from __future__ import annotations

import os

import pytest
from litex.soc.interconnect import axi, wishbone
from migen import If, Module, Signal, run_simulation
from test_hp_posted import LATENCY, SIZE, Sim

from soc.zm_axi_share import AXIShare
from soc.zm_hp import CPU_BASE, DDR_BASE, WishboneHP, hp_interface
from soc.zm_simaxi import ZMSimAXIRAM

STREAM_BASE = DDR_BASE + 0x8000  # the streamer's half of the model's 64 KiB
LIMIT = 1500  # cycles a VU access may take before it counts as starved


class Streamer(Module):
    """Single-beat reads (up to 8 in flight) and writes, back to back, forever: a CHISEL fill's traffic."""

    def __init__(self, hp: axi.AXIInterface) -> None:
        self.reads, self.writes = Signal(32), Signal(32)
        flight, ra, wa = Signal(5), Signal(12), Signal(12)
        self.comb += [
            hp.ar.size.eq(3), hp.ar.burst.eq(1), hp.ar.len.eq(0), hp.ar.cache.eq(0b0011),
            hp.aw.size.eq(2), hp.aw.burst.eq(1), hp.aw.len.eq(0), hp.w.last.eq(1), hp.w.strb.eq(0xF),
            hp.r.ready.eq(1), hp.b.ready.eq(1),
            hp.ar.addr.eq(STREAM_BASE + (ra << 3)), hp.aw.addr.eq(STREAM_BASE + 0x4000 + (wa << 2)),
            hp.w.data.eq(0x5A5A0000 | wa),
        ]  # fmt: skip
        take = hp.r.valid & hp.r.ready
        self.sync += [
            hp.ar.valid.eq(flight < 8),
            If(hp.ar.valid & hp.ar.ready, ra.eq(ra + 1)),
            flight.eq(flight + (hp.ar.valid & hp.ar.ready) - take),
            If(take, self.reads.eq(self.reads + 1)),
            hp.aw.valid.eq(1), hp.w.valid.eq(1),
            If(hp.aw.valid & hp.aw.ready, hp.aw.valid.eq(0), wa.eq(wa + 1)),
            If(hp.w.valid & hp.w.ready, hp.w.valid.eq(0)),
            If(hp.b.valid, self.writes.eq(self.writes + 1)),
        ]  # fmt: skip


class Bench(Module):
    def __init__(self, share: bool, break_: str = "") -> None:
        self.vu = wishbone.Interface(data_width=32, address_width=32, addressing="word")
        vu_hp, ch_hp, port = hp_interface(), hp_interface(), hp_interface()
        self.submodules.bridge = WishboneHP(self.vu, vu_hp, 8)
        self.submodules.stream = Streamer(ch_hp)
        masters = [ch_hp, vu_hp]
        self.submodules.arb = AXIShare(masters, port, break_) if share else axi.AXIArbiter(masters, port)
        self.submodules.ram = ZMSimAXIRAM(SIZE, [port], latency=LATENCY, wr32=True, reads=4)


def _beat(bus: wishbone.Interface, addr: int, value: int | None = None) -> Sim:
    yield bus.adr.eq(addr >> 2)
    yield bus.we.eq(value is not None)
    yield bus.dat_w.eq(value or 0)
    yield bus.sel.eq(0xF)
    yield bus.cti.eq(0)
    yield bus.cyc.eq(1)
    yield bus.stb.eq(1)
    yield
    n = 1
    while not (yield bus.ack) and n < LIMIT:
        yield
        n += 1
    data = yield bus.dat_r
    yield bus.cyc.eq(0)
    yield bus.stb.eq(0)
    yield
    return data, n


def _run(share: bool, break_: str = "") -> dict[str, object]:
    b, got = Bench(share, break_), {"worst": 0, "data": []}
    n_total = [0]

    def clock() -> Sim:
        while "writes" not in got:
            n_total[0] += 1
            yield

    def vu() -> Sim:
        for _ in range(50):  # the stream gets going first
            yield
        for i in range(8):
            _, n = yield from _beat(b.vu, CPU_BASE + 0x100 + 64 * i, 0xC0DE00 + i)
            got["worst"] = max(got["worst"], n)
        for i in range(8):
            d, n = yield from _beat(b.vu, CPU_BASE + 0x100 + 64 * i)
            got["worst"] = max(got["worst"], n)
            got["data"].append(d)
        got["reads"] = yield b.stream.reads
        got["writes"] = yield b.stream.writes
        got["cycles"] = n_total[0]

    run_simulation(b, [vu(), clock()])
    return got


def test_litex_arbiter_starves_the_vu_behind_a_stream() -> None:
    assert _run(share=False)["worst"] >= LIMIT, "the stream should hold the port: if not, revisit AXIShare's need"


def test_the_share_bounds_the_vu_and_keeps_the_stream_and_the_data() -> None:
    got = _run(share=True)
    assert got["worst"] < 400, f"a VU access took {got['worst']} cycles beside the stream"
    assert got["data"] == [0xC0DE00 + i for i in range(8)]
    # the stream kept its share of the port: at least a beat every 8 cycles each way while the VU ran
    assert got["reads"] * 8 > got["cycles"] and got["writes"] * 8 > got["cycles"], got


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="the break tests run with ZM_RTL_BREAK=1")
def test_break_r_routed_by_the_last_issuer_is_caught() -> None:
    got = _run(share=True, break_="last")
    assert got["data"] != [0xC0DE00 + i for i in range(8)] or got["worst"] >= LIMIT
