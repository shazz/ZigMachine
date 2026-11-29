"""Randomised CHISEL POLY ops (HW 1.21.0, R85 phase B: PEREGRINE's CHISEL S2) in the blitter script format, mixed
with AFFINE and the v1 ops so stale registers cross between them. Polygon lists are written to cart RAM with `m`
lines: convex hulls of 3..9 Q4 vertices (test_rtl_polyspan.py's shapes), a tenth of them anywhere in the i16 range, now and then a record with a vertex
count the op skips (0, 2, 10..255), a misaligned list or one running off cart RAM (refused), on random textures,
minterms, keys and clips. The RTL is built with POLY = 1 (test_rtl_blitter.py)."""

from blitter_scripts import Script
from blitter_tex import LIST_AT, TexScript, mm
from test_rtl_polyspan import _shape

POLY = mm.BLIT_CMD_POLY
REC = mm.BLIT_POLY_BYTES


class PolyScript(TexScript):
    def polyop(self) -> None:
        r = self.r
        self.tex_common(POLY)
        n = r.choice([1, 2, 4, 8, 16, 0, 40])
        at = LIST_AT + 0x2000 + r.randrange(0, 0x1000, 4) + (2 if r.random() < 0.04 else 0)  # misaligned: refused
        if r.random() < 0.05:  # a list that runs off cart RAM: refused
            at = mm.CART_RAM_TOP - REC * max(n, 1) + 4
        for k in range(min(n, 24)):  # the rest of a long list is whatever memory holds (its counts mostly skip)
            pts = [(x // 4, y // 4) if r.random() < 0.5 else (x, y) for x, y in _shape(r)][:9]
            if r.random() < 0.1:  # the whole i16 range: slopes past the +-2^26 clamp, the << 4 that wraps
                pts = [(r.randint(-32768, 32767), r.randint(-32768, 32767)) for _ in range(r.randint(3, 9))]
            nv = len(pts) if r.random() > 0.15 else r.choice([0, 2, 10, 12, 15, 255])  # skipped: never drawn
            rec = at + REC * k
            self.lines.append(f"m16 {rec:#x} {nv | r.randrange(256) << 8:#x}")
            self.lines.append(f"m16 {rec + 2:#x} 0")
            for i, (x, y) in enumerate(pts):
                self.lines += [f"m16 {rec + 4 + 4 * i:#x} {x & 0xFFFF:#x}", f"m16 {rec + 6 + 4 * i:#x} {y & 0xFFFF:#x}"]
        self.w(32, mm.BLIT_SPAN_BASE, at, 0.97)
        self.w(16, mm.BLIT_SPAN_COUNT, n, 0.97)
        self.run()


def make_poly_script(seed: int, n: int) -> Script:
    """n ops: POLY three times as often as each other op."""
    s = PolyScript(seed)
    ops = [s.polyop, s.affine, s.polyop, s.fill, s.polyop, s.blit]
    for i in range(n):
        if i % 50 == 49:
            s.lines.append(f"seed {seed + i}")
        ops[i % len(ops)]()
    return s
