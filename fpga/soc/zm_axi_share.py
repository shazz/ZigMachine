"""One HP port shared by AXI masters that keep requests in flight (R85 phase C: CHISEL and VU1 on HP2).

LiteX's AXIArbiter hands a channel to another master only once the granted one has nothing outstanding; CHISEL keeps
up to its READS single-beat reads in flight back to back and VU1 up to 8 posted stores, so with it one master starves
for a whole fill or a whole job (tests/test_axi_share.py measures it). Here the masters share the port a TRANSACTION
at a time, round robin, with requests of both in flight together:

- **Reads**: each AR handshake goes to the next master that asks; the master of each accepted AR is pushed into an
  order FIFO, and the R beats go to the FIFO's head until its RLAST.
- **Writes**: an AW and its W beats go together (the W channel follows its AW: AXI3 with one ID); the master is pushed
  into a B FIFO at the AW, and each B goes to its head.
- **Every request uses the port's one AXI ID**, so the slave answers in order (AXI's same-ID rule), which is what the
  FIFOs assume. The masters' own IDs are not used (every master here sends 0).
"""

from __future__ import annotations

from litex.gen import LiteXModule
from litex.soc.interconnect import axi
from migen import Array, If, Memory, Mux, Signal

DEPTH = 32  # requests in flight on the port, both channels: CHISEL's reads + the VU's posted stores, with room


class _Order(LiteXModule):
    """A FIFO of master indexes: `push(i)` on an accepted request, `head` answered until `pop`."""

    def __init__(self, n: int) -> None:
        self.din, self.push, self.pop, self.head = Signal(max=max(n, 2)), Signal(), Signal(), Signal(max=max(n, 2))
        self.full, self.empty = Signal(), Signal()
        mem = Memory(len(self.din), DEPTH)
        wr, rd = mem.get_port(write_capable=True), mem.get_port(async_read=True)
        self.specials += mem, wr, rd
        w, r, level = Signal(max=DEPTH), Signal(max=DEPTH), Signal(max=DEPTH + 1)
        self.comb += [
            wr.adr.eq(w), wr.dat_w.eq(self.din), wr.we.eq(self.push), rd.adr.eq(r), self.head.eq(rd.dat_r),
            self.full.eq(level == DEPTH), self.empty.eq(level == 0),
        ]  # fmt: skip
        self.sync += [
            If(self.push, w.eq(Mux(w == DEPTH - 1, 0, w + 1))),
            If(self.pop, r.eq(Mux(r == DEPTH - 1, 0, r + 1))),
            level.eq(level + self.push - self.pop),
        ]


def _pick(asks: list[Signal], last: Signal) -> Array:  # Array: a Migen mux over the masters
    """Round robin: the first master after `last` that asks (`last` itself if no other does)."""
    n = len(asks)
    rows = []
    for lst in range(n):
        sel = lst
        for k in reversed(range(1, n + 1)):  # the nearest asker after `lst` wins: built from the farthest in
            i = (lst + k) % n
            sel = Mux(asks[i], i, sel)
        rows.append(sel)
    return Array(rows)[last]


class AXIShare(LiteXModule):
    """`masters` onto `target` (one HP port), a transaction at a time each, several in flight."""

    def __init__(self, masters: list[axi.AXIInterface], target: axi.AXIInterface, break_: str = "") -> None:
        """`break_` = "last": tests/test_axi_share.py's mutant, R beats routed to the master of the LAST AR, not the
        order FIFO's head."""
        n = len(masters)
        self.rq, self.wq = _Order(n), _Order(n)
        r_last, w_last, w_owner, w_busy = Signal(max=max(n, 2)), Signal(max=max(n, 2)), Signal(max=max(n, 2)), Signal()
        r_sel, r_to = Signal(max=max(n, 2)), Signal(max=max(n, 2))
        self.comb += [r_sel.eq(_pick([m.ar.valid for m in masters], r_last)),
                      r_to.eq(r_last if break_ == "last" else self.rq.head)]
        ar_ok = ~self.rq.full
        arm = Array(m.ar for m in masters)
        self.comb += [
            target.ar.valid.eq(arm[r_sel].valid & ar_ok), target.ar.addr.eq(arm[r_sel].addr),
            target.ar.len.eq(arm[r_sel].len), target.ar.size.eq(arm[r_sel].size), target.ar.burst.eq(arm[r_sel].burst),
            target.ar.cache.eq(arm[r_sel].cache), target.ar.prot.eq(arm[r_sel].prot), target.ar.lock.eq(arm[r_sel].lock),
            target.ar.qos.eq(arm[r_sel].qos), target.ar.id.eq(0),
            self.rq.din.eq(r_sel), self.rq.push.eq(target.ar.valid & target.ar.ready),
        ]  # fmt: skip
        for i, m in enumerate(masters):
            self.comb += [
                m.ar.ready.eq((r_sel == i) & ar_ok & target.ar.ready),
                m.r.valid.eq(target.r.valid & ~self.rq.empty & (r_to == i)),
                m.r.data.eq(target.r.data), m.r.last.eq(target.r.last), m.r.resp.eq(target.r.resp), m.r.id.eq(0),
                m.b.valid.eq(target.b.valid & ~self.wq.empty & (self.wq.head == i)),
                m.b.resp.eq(target.b.resp), m.b.id.eq(0),
            ]  # fmt: skip
        rm = Array(m.r for m in masters)
        bm = Array(m.b for m in masters)
        self.comb += [
            target.r.ready.eq(~self.rq.empty & rm[r_to].ready),
            self.rq.pop.eq(target.r.valid & target.r.ready & target.r.last),
            target.b.ready.eq(~self.wq.empty & bm[self.wq.head].ready),
            self.wq.pop.eq(target.b.valid & target.b.ready),
        ]  # fmt: skip
        self.sync += If(target.ar.valid & target.ar.ready, r_last.eq(r_sel))
        # Writes: an AW and its W burst together, the owner held from the AW to its W's last beat.
        w_pick = Signal(max=max(n, 2))
        self.comb += w_pick.eq(_pick([m.aw.valid for m in masters], w_last))
        awm, wm = Array(m.aw for m in masters), Array(m.w for m in masters)
        aw_go = Signal()
        self.comb += [
            target.aw.valid.eq(~w_busy & awm[w_pick].valid & ~self.wq.full), target.aw.addr.eq(awm[w_pick].addr),
            target.aw.len.eq(awm[w_pick].len), target.aw.size.eq(awm[w_pick].size), target.aw.burst.eq(awm[w_pick].burst),
            target.aw.cache.eq(awm[w_pick].cache), target.aw.prot.eq(awm[w_pick].prot), target.aw.lock.eq(awm[w_pick].lock),
            target.aw.qos.eq(awm[w_pick].qos), target.aw.id.eq(0),
            aw_go.eq(target.aw.valid & target.aw.ready),
            self.wq.din.eq(w_pick), self.wq.push.eq(aw_go),
            target.w.valid.eq(w_busy & wm[w_owner].valid), target.w.data.eq(wm[w_owner].data),
            target.w.strb.eq(wm[w_owner].strb), target.w.last.eq(wm[w_owner].last), target.w.id.eq(0),
        ]  # fmt: skip
        for i, m in enumerate(masters):
            self.comb += [
                m.aw.ready.eq(~w_busy & (w_pick == i) & ~self.wq.full & target.aw.ready),
                m.w.ready.eq(w_busy & (w_owner == i) & target.w.ready),
            ]  # fmt: skip
        self.sync += [
            If(aw_go, w_busy.eq(1), w_owner.eq(w_pick), w_last.eq(w_pick)),
            If(target.w.valid & target.w.ready & target.w.last, w_busy.eq(0)),
        ]
