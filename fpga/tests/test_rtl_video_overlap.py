"""PEREGRINE's overlapped pass (rtl/video/zm_video_comp.v OVERLAP, R85 improvement 4) against the
wasm machine: the same corpus, the same pixel-for-pixel replays as tests/test_rtl_video.py and
tests/test_rtl_linemajor.py, on the RTL built with the OVERLAP soc/board_soc.py PEREGRINE_FRESCO
names. Bit 0 runs the mix behind the paint inside a pass (the mixer reads only the pairs the
painter has finished), bit 1 makes a CLEAR fill lazy (generation tags on the line buffer).

The replays serve memory with random stalls (video_mem.h), so the painter and the mixer meet at
every distance; the timing replays must cost fewer clocks than KESTREL's RTL; the lazy fill also
runs with a 1-bit generation, so its guard (a real fill before a generation comes round) runs every
other line. The break tests (ZM_RTL_BREAK=1) take each rule out of an OVERLAP build.
"""

import json
import os
import re
import shutil
from pathlib import Path

import pytest
import test_rtl_linemajor as lm  # the line-major keys, and leonard's recording
import test_rtl_video as rv  # the corpus and its recording

from soc import board_soc

video_rtl, video_dump, FPGA = rv.video_rtl, rv.video_dump, rv.FPGA
OVERLAP = board_soc.PEREGRINE_FRESCO.fresco_overlap
MUTANTS = json.loads((FPGA / "tests" / "tb" / "video_ovl_mutants.json").read_text())


def _build(lazy_gw: int | None = None) -> Path:
    assert (FPGA / "gen" / "memmap.vh").exists(), "run `make memmap` first"
    video_dump.memmap_header()
    return video_rtl.build_tb(overlap=OVERLAP, lazy_gw=lazy_gw)


@pytest.fixture(scope="session")
def tb() -> Path:
    return _build()


@pytest.fixture(scope="session")
def tb_gw1() -> Path:
    return _build(lazy_gw=1)


def _ok(r: object, frames: list[int]) -> None:
    assert r.returncode == 0, r.stdout + r.stderr  # type: ignore[attr-defined]  # CompletedProcess
    assert r.stdout.count("-> MATCH") == len(frames)  # type: ignore[attr-defined]


def test_peregrine_overlaps_both_ways() -> None:
    assert OVERLAP == 3 and board_soc.KESTREL_V13_ASTRO.fresco_overlap == 0


@pytest.mark.parametrize("fuse", [False, True], ids=["bg", "fused"])
@pytest.mark.parametrize("key", rv.KEYS)
def test_an_overlapped_pass_matches_the_machine(tb: Path, key: str, fuse: bool) -> None:
    d, frames, _ = rv._source(key)
    _ok(video_rtl.replay(tb, d, frames, fuse=fuse), frames)


# s:truecolor replayed as ONE forced group DIFFERs on KESTREL's unchanged RTL too, with the same 90,020
# bad pixels (integrate/peregrine-1, freshly synthesised frames, 28 Nov): not an OVERLAP question.
LM_KEYS = [k for k in lm.KEYS if k != "s:truecolor"]


@pytest.mark.parametrize("key", LM_KEYS)
def test_an_overlapped_line_major_group_matches_the_machine(tb: Path, key: str) -> None:
    d, frames = lm._source(key)
    _ok(video_rtl.replay(tb, d, frames, fuse=True, extra=("--line-major",)), frames)
    if key in lm.MULTI:
        _ok(video_rtl.replay(tb, d, frames, fuse=True, extra=("--line-major", "--nopfb")), frames)


@pytest.mark.parametrize("key", ["tutorial", "union_intro", "leonard", "s:worst", "s:alpha"])
def test_a_lazy_fill_that_wraps_every_other_line_still_matches(tb_gw1: Path, key: str) -> None:
    d, frames = lm._source(key)
    _ok(video_rtl.replay(tb_gw1, d, frames, fuse=True, extra=("--line-major",)), frames)


def _clocks(out: str) -> int:
    return sum(int(c) for c in re.findall(r"(\d+) clocks/frame", out))


@pytest.mark.parametrize("key", ["leonard", "union_intro", "s:worst", "tutorial"])
def test_an_overlapped_group_costs_fewer_clocks(tb: Path, key: str) -> None:
    """Against the HP's first-beat latency: line-major, no PFB store, as the board runs a group. s:worst
    (4 medium planes over BEAM: no fused clear, paint-bound at a pixel a clock) gains least, ~22 %."""
    d, frames = lm._source(key)
    args = ("--line-major", "--nopfb")
    old = video_rtl.replay(video_rtl.build_tb(), d, frames, timing=rv.HP_LATENCY, fuse=True, extra=args)
    new = video_rtl.replay(tb, d, frames, timing=rv.HP_LATENCY, fuse=True, extra=args)
    _ok(old, frames)
    _ok(new, frames)
    assert _clocks(new.stdout) < 0.8 * _clocks(old.stdout)


def test_a_frame_with_no_plane_costs_no_more_than_on_kestrels_rtl(tb: Path) -> None:
    """dhs_0pxl0reg enables no plane (its picture is BEAM colour 0 per line): BG + MIX passes, which
    OVERLAP leaves exactly as they were. Same pixels, and not one clock more (the board's p0 regression
    of 28 Nov was the planner's, cycles/vdirty.h vd_untimed, not the RTL's)."""
    d, frames, _ = rv._source("dhs_0pxl0reg")
    old = video_rtl.replay(video_rtl.build_tb(), d, frames, timing=rv.HP_LATENCY, fuse=True)
    new = video_rtl.replay(tb, d, frames, timing=rv.HP_LATENCY, fuse=True)
    _ok(old, frames)
    _ok(new, frames)
    assert "planes 0 " in new.stdout and _clocks(new.stdout) <= _clocks(old.stdout)


@pytest.fixture(scope="session")
def out_tb() -> Path:
    video_dump.memmap_header()
    return video_rtl.build_tb(out=True, overlap=OVERLAP)


@pytest.mark.parametrize("key", rv.WIRE_KEYS)
def test_overlapped_frames_on_the_wire_are_the_browsers_picture(out_tb: Path, key: str) -> None:
    d, frames, _ = rv._source(key)
    r = video_rtl.wire(out_tb, rv.WIRE, d, frames)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "-> MATCH" in r.stdout


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
@pytest.mark.parametrize("mutant", MUTANTS, ids=[m["id"] for m in MUTANTS])
def test_a_broken_overlap_rule_is_caught(mutant: dict) -> None:
    name, file, old, new, key = (mutant[k] for k in ("id", "file", "old", "new", "catch"))
    work = FPGA / "build" / "tests" / "mutants" / name
    shutil.rmtree(work, ignore_errors=True)
    shutil.copytree(video_rtl.RTL, work / "rtl")
    text = (work / "rtl" / file).read_text()
    assert text.count(old) == 1, f"{name}: the text to break is not unique in {file}"
    (work / "rtl" / file).write_text(text.replace(old, new))
    video_dump.memmap_header()
    exe = video_rtl.build_tb(work / "rtl", work, overlap=OVERLAP, lazy_gw=mutant.get("lazy_gw"))
    d, frames = lm._source(key)
    r = video_rtl.replay(exe, d, frames, fuse=bool(mutant.get("fuse")))
    assert r.returncode != 0, f"{name} went unnoticed on {key}:\n{r.stdout}"
