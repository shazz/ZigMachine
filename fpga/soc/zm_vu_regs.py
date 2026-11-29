"""VU1's register block (docs/hardware/studies/PEREGRINE_VU.md section 7), seen by ZIGGY at VU_WINDOW and by the VU at
VU_REGS. Flops, not a BRAM: a dozen words, each with one writer.

| Word | Name | ZIGGY | VU | |
|---|---|---|---|---|
| 0 | CTRL | RW | R | bit 0 RUN: the VU leaves reset (its program is in the cart's memory at PROG) |
| 1 | PROG | RW | R | the program's linear offset in the cart's memory (4 KiB aligned): the VU's 0x4000_0000 |
| 2 | PSIZE | RW | R | the program window's bytes (image + bss + stack), the fence's second region |
| 3 | LIN | RW | R | the cart's linear memory's bytes: the VU's [0, LIN) is the cart's memory, the fence's first |
| 4 | JOB | W: a kick | R | the posted job's linear address; a store also counts HEAD up |
| 5 | HEAD | R | R | jobs kicked since RUN |
| 6 | DONE | R | W | jobs answered (the VU's store is held until its own stores are in DDR: soc/zm_io_fence.py) |
| 7 | FREE | W | R | lists freed: ZIGGY's count of drawn lists (the VU's list phase waits for it) |
| 8 | CYCLES | R | R | sys clocks since RUN |
| 9 | FAULT | R | R | bit 31: the VU reached outside its two windows (held in reset since), bits 29:0 its word address |
| 10 | ID | R | R | 0x5A4D5655 'ZMVU' |

ZIGGY's side is M-only (outside every seal window): the cart asks through the firmware (hostVuJob).
"""

from __future__ import annotations

from typing import Any

from litex.gen import LiteXModule
from migen import Case, Cat, Constant, If, Signal

ID = 0x5A4D5655  # 'ZMVU'
CTRL, PROG, PSIZE, LIN, JOB, HEAD, DONE, FREE, CYCLES, FAULT, REG_ID = range(11)

# LiteX wishbone.Interface: untyped, its signals are attributes made at runtime.
Bus = Any


def _slave(bus: Bus, regs: dict[int, Any], writes: dict[int, Any]) -> list[Any]:  # Any: Migen statements
    """One cycle a word: reads from `regs`, writes as `writes[word](value)` statements."""
    word = bus.adr[:4]
    hit = bus.cyc & bus.stb & ~bus.ack
    return [
        bus.ack.eq(hit),
        If(hit & ~bus.we, Case(word, {**{k: bus.dat_r.eq(v) for k, v in regs.items()}, "default": bus.dat_r.eq(0)})),
        If(hit & bus.we, Case(word, {k: f(bus.dat_w) for k, f in writes.items()})),
    ]


class VuRegs(LiteXModule):
    """`cart`: ZIGGY's side; `vu`: the VU's. `fault` / `fault_adr`: the VU's map caught a bad address."""

    def __init__(self, cart: Bus, vu: Bus, fault: Signal, fault_adr: Signal) -> None:
        self.run, self.prog, self.psize, self.lin = Signal(), Signal(32), Signal(32), Signal(32)
        self.faulted = Signal()
        job, head, done, free, cycles = Signal(32), Signal(32), Signal(32), Signal(32), Signal(32)
        fadr = Signal(30)
        self.sync += [
            If(self.run, cycles.eq(cycles + 1)).Else(cycles.eq(0), self.faulted.eq(0)),
            If(fault & ~self.faulted & self.run, self.faulted.eq(1), fadr.eq(fault_adr)),
        ]
        both = {PROG: self.prog, PSIZE: self.psize, LIN: self.lin, JOB: job, HEAD: head, DONE: done, FREE: free,
                CYCLES: cycles, FAULT: Cat(fadr, Constant(0, 1), self.faulted), REG_ID: ID}  # fmt: skip
        self.sync += _slave(cart, {CTRL: self.run, **both}, {
            CTRL: lambda v: [self.run.eq(v[0]), If(~v[0], head.eq(0), done.eq(0), free.eq(0))],
            PROG: lambda v: self.prog.eq(v), PSIZE: lambda v: self.psize.eq(v), LIN: lambda v: self.lin.eq(v),
            JOB: lambda v: [job.eq(v), head.eq(head + 1)],
            FREE: lambda v: free.eq(v),
        })  # fmt: skip
        self.sync += _slave(vu, {CTRL: self.run, **both}, {DONE: lambda v: done.eq(v)})
