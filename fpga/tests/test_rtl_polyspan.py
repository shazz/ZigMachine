"""zm_blit_poly (CHISEL S2, R85 phase B step 1): a convex polygon to flat spans in hardware, against the racer's
own emitter (apps/zig/scenes/racer/poly.zig through tests/polyspan_ref), span for span. Shapes: random convex
hulls of 3..9 vertices in both windings, slivers, flat tops and bottoms, points, edges off every side, clip rows
and widths, the racer's viewport (rows 12..188 of 320). Vertices stay within +-8000 Q4 (the emitter's i32
`<< 4` of a slope never wraps there; the racer's records are guard-band clipped well inside it).

Needs Verilator (skipped without it). Break tests (ZM_RTL_BREAK=1) break one rule of the RTL at a time and
require a failure."""

import math
import os
import random
import re
import shutil
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
BUILD = FPGA / "build" / "tests" / "polyspan"
ZIG = os.environ.get("ZIG", str(Path.home() / ".local/zig/0.16.0/zig"))
EMITTER = FPGA.parent / "apps/zig/scenes/racer/poly.zig"
MODEL = FPGA.parent / "machine/blitter_poly.zig"  # the browser's POLY: the oracle fails if it differs from EMITTER
RTL = ["rtl/blitter/zm_blit_poly.v"]

pytestmark = pytest.mark.skipif(shutil.which("verilator") is None, reason="needs verilator")

# (id, text, broken text): each must make the testbench fail on the seed-1 script.
MUTANTS = [
    ("first_row_bias", "18'sd7) >>> 4", "18'sd8) >>> 4"),
    ("span_bias", "r0 <= (r + 32'sd32767) >>> 16", "r0 <= (r + 32'sd32768) >>> 16"),
    ("slope_clamp", "sh4 > 32'sd67108864 ? 32'sd67108864", "sh4 > 32'sd33554432 ? 32'sd33554432"),
    ("no_start_step", "late <= y > first_r;", "late <= 1'b0;"),
    ("wrap_at_n", "ia + 4'd1 == nv ? 4'd0", "ia + 4'd1 == 4'd9 ? 4'd0"),
    ("div_sign", "dneg <= num[31] ^ h[16];", "dneg <= h[16];"),
    ("clip_width", "x1 <= r0 > wd ? wd : r0;", "x1 <= r0 > wd + 1 ? wd + 1 : r0;"),
]


def _shape(r: random.Random) -> list[tuple[int, int]]:
    kind = r.choice(["hull", "hull", "hull", "quad", "sliver", "flat", "point", "big", "regular", "shallow"])
    cx, cy = r.randint(-800, 5900), r.randint(-800, 3900)
    if kind == "shallow":  # an edge of 1-3 sixteenths crossing a row centre, 70-500 px across: the slope clamp
        y0 = 16 * r.randint(-10, 240) + 7
        dx = r.choice([-1, 1]) * r.randint(1100, 8000)
        return [(cx, y0), (max(-8000, min(8000, cx + dx)), y0 + r.randint(1, 3)), (cx + r.randint(-300, 300), y0 + r.randint(16, 900))]
    if kind == "point":
        return [(cx, cy)] * r.randint(3, 4)
    if kind == "quad":  # the racer's typical record: a projected quad
        w, h = r.randint(1, 900), r.randint(1, 600)
        return [(cx, cy), (cx + w, cy + r.randint(-40, 40)), (cx + w + r.randint(-200, 200), cy + h), (cx, cy + h)]
    if kind == "sliver":
        return [(cx, cy), (cx + r.randint(-3, 3), cy + r.randint(-2000, 2000)), (cx + r.randint(-20, 20), cy + r.randint(-9, 9))]
    if kind == "flat":
        y2 = cy + r.choice([-1, 1]) * r.randint(1, 1500)
        return [(cx, cy), (cx + r.randint(1, 2000), cy), (cx + r.randint(-500, 2500), y2)]
    if kind == "regular":
        n, rad, a0 = r.randint(3, 9), r.randint(1, 3000), r.random() * 6.3
        return [(cx + round(rad * math.cos(a0 + 6.2832 * k / n)), cy + round(rad * math.sin(a0 + 6.2832 * k / n))) for k in range(n)]
    span = 7000 if kind == "big" else r.randint(4, 1500)
    pts = {(max(-8000, min(8000, cx + r.randint(-span, span))), max(-8000, min(8000, cy + r.randint(-span, span)))) for _ in range(12)}
    return _hull(sorted(pts))[: r.randint(3, 9)] if len(pts) >= 3 else [(cx, cy)] * 3


def _hull(p: list[tuple[int, int]]) -> list[tuple[int, int]]:
    """Andrew's monotone chain: the convex hull, counter-clockwise, collinear points dropped."""
    def cross(o: tuple[int, int], a: tuple[int, int], b: tuple[int, int]) -> int:
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    lo: list[tuple[int, int]] = []
    hi: list[tuple[int, int]] = []
    for q in p:
        while len(lo) >= 2 and cross(lo[-2], lo[-1], q) <= 0:
            lo.pop()
        lo.append(q)
    for q in reversed(p):
        while len(hi) >= 2 and cross(hi[-2], hi[-1], q) <= 0:
            hi.pop()
        hi.append(q)
    h = lo[:-1] + hi[:-1]
    return h if len(h) >= 3 else (h + h * 3)[:3]


def make_script(seed: int, count: int = 4000) -> str:
    r = random.Random(seed)
    out = []
    for _ in range(count):
        pts = _shape(r)
        if r.random() < 0.5:
            pts.reverse()  # both windings
        ymin, ymax, w = r.choice([(12, 188, 320), (12, 188, 320), (0, 200, 320), (0, 400, 640), (50, 60, 100), (-5, 3, 8)])
        coords = " ".join(f"{x} {y}" for x, y in pts)
        out.append(f"p {ymin} {ymax} {w} {r.randint(0, 255)} {len(pts)} {coords}")
    return "\n".join(out) + "\n"


def _run(cmd: list[str], env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, cwd=BUILD, capture_output=True, text=True, timeout=600, check=False,
                          env={**os.environ, **(env or {})})


def build_tb(root: Path = FPGA, out: Path = BUILD / "obj") -> Path:
    cmd = ["verilator", "--cc", "--exe", "--build", "-j", "4", "-O2", "-Wall", "-Wno-fatal", "--top-module", "zm_blit_poly"]
    cmd += ["--Mdir", str(out), "-o", "polyspan_tb", *(str(root / s) for s in RTL), str(FPGA / "tests/tb/polyspan_tb.cpp")]
    r = subprocess.run(cmd, capture_output=True, text=True, check=False)
    assert r.returncode == 0, r.stdout + r.stderr
    return out / "polyspan_tb"


@pytest.fixture(scope="module")
def oracle() -> dict[str, Path]:
    BUILD.mkdir(parents=True, exist_ok=True)
    root = FPGA / "tests/polyspan_ref/polyspan_ref.zig"
    cmd = [ZIG, "build-exe", "-OReleaseSafe", "--dep", "poly", "--dep", "mpoly", f"-Mroot={root}", f"-Mpoly={EMITTER}", f"-Mmpoly={MODEL}"]
    subprocess.run([*cmd, f"-femit-bin={BUILD / 'polyspan_ref'}"], check=True, cwd=BUILD)
    for seed in (1, 2):
        (BUILD / f"seed{seed}.txt").write_text(make_script(seed))
        r = _run([str(BUILD / "polyspan_ref"), f"seed{seed}.txt", f"seed{seed}.trace"])
        assert r.returncode == 0, r.stderr
    return {f"seed{s}": BUILD / f"seed{s}.trace" for s in (1, 2)}


def test_the_scripts_draw_and_clip(oracle: dict[str, Path]) -> None:
    trace = oracle["seed1"].read_text().split("\n")
    spans = [t for t in trace if t.startswith("s")]
    assert len(spans) > 100_000
    assert any(t.split()[2] == "0" for t in spans) and any(t.split()[3] == "320" for t in spans)  # clipped both sides


@pytest.mark.parametrize("seed", [1, 2])
def test_the_rtl_matches_the_emitter_span_for_span(seed: int, oracle: dict[str, Path]) -> None:
    r = _run([str(build_tb()), f"seed{seed}.txt", str(oracle[f"seed{seed}"])])
    print(r.stdout)
    assert r.returncode == 0 and "bit-exact" in r.stdout, r.stdout + r.stderr


def test_the_rtl_holds_its_spans_under_backpressure(oracle: dict[str, Path]) -> None:
    r = _run([str(build_tb()), "seed1.txt", str(oracle["seed1"])], env={"ZM_POLY_STALL": "1"})
    assert r.returncode == 0 and "bit-exact" in r.stdout, r.stdout + r.stderr


def test_four_clocks_a_span_between_edge_setups(oracle: dict[str, Path]) -> None:
    """Throughput: clocks <= vertex loads + per polygon (start + scan + init + done) + 40 an edge + 4 a span."""
    r = _run([str(build_tb()), "seed1.txt", str(oracle["seed1"])])
    m = re.search(r"(\d+) polygons, (\d+) spans, (\d+) clocks", r.stdout)
    assert m, r.stdout
    polys, spans, clocks = map(int, m.groups())
    loads = sum(int(line.split()[5]) for line in (BUILD / "seed1.txt").read_text().splitlines())
    assert clocks <= loads + polys * (4 + 9) + 2 * loads * 40 + 4 * spans + 1


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
@pytest.mark.parametrize(("name", "old", "new"), MUTANTS, ids=[m[0] for m in MUTANTS])
def test_a_broken_polyspan_rule_is_caught(name: str, old: str, new: str, oracle: dict[str, Path]) -> None:
    work = BUILD / "mutants" / name
    shutil.rmtree(work, ignore_errors=True)
    (work / "rtl/blitter").mkdir(parents=True)
    text = (FPGA / RTL[0]).read_text()
    assert text.count(old) == 1, f"{name}: the text to break is not unique"
    (work / RTL[0]).write_text(text.replace(old, new))
    r = _run([str(build_tb(work, work / "obj")), "seed1.txt", str(oracle["seed1"])])
    assert r.returncode != 0, f"{name}: the broken RTL still matched\n{r.stdout}"
