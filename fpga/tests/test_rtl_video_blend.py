"""PEREGRINE's blend modes and true-colour key (rtl/video/zm_video_comp.v BLEND, HW 1.22.0, R1 / R85 7a)
against the wasm machine.

The machine is the spec (machine/video_blend.zig): it records each plane's line (hwMixLine) next to the
frame, and its own picture (hwMixPtr, f<N>.mpic); vmix (tools/video_dump/vmix.c) rebuilds the picture
independently from the PFBs and those records, and the two must agree on every frame, the ALPHA-only
corpus included (so vmix's Chrome proof, tests/test_video_mix.py, still covers the machine's mixer).
The RTL, built with BLEND as soc/board_soc.py's PEREGRINE_BLEND names it (and with OVERLAP, as
PEREGRINE_ALL_BLEND_SYS111 does), must then match the machine pixel for pixel on the whole corpus and
on s:blend (every mode on every plane span, per-line modes, the key and a per-line TC_KEY), plane-major
and line-major, and on the wire. KESTREL's RTL must NOT match s:blend: the scenario exercises the modes.
The break tests (ZM_RTL_BREAK=1) take each rule out of a BLEND build.
"""

import json
import os
import shutil
from pathlib import Path

import pytest
import test_rtl_linemajor as lm
import test_rtl_video as rv

from soc import board_soc

video_rtl, video_dump, FPGA = rv.video_rtl, rv.video_dump, rv.FPGA
BLEND = ("blend", [1, 2, 3, 4])
COVER = {"blend_add", "blend_sub", "blend_mul", "blend_per_line", "tc_key", "tc_key_per_line", "layered",
         "mode_truecolor", "mode_truecolor_full", "mode_normal", "alpha_partial", "alpha_zero"}  # fmt: skip
MUTANTS = json.loads((FPGA / "tests" / "tb" / "video_blend_mutants.json").read_text())
KEYS = rv.KEYS + ["s:blend"]


def _source(key: str) -> tuple[Path, list[int]]:
    if key != "s:blend":
        return lm._source(key)
    d = video_dump.OUT / "_synth" / BLEND[0]
    return (d if (d / f"f{BLEND[1][-1]}.pfb").exists() else video_dump.synth(BLEND[0])), BLEND[1]


def _build(overlap: int = 0, rtl: Path | None = None, work: Path | None = None, out: bool = False) -> Path:
    assert (FPGA / "gen" / "memmap.vh").exists(), "run `make memmap` first"
    video_dump.memmap_header()
    if rtl is None:
        return video_rtl.build_tb(out=out, overlap=overlap, blend=1)
    return video_rtl.build_tb(rtl, work, out=out, overlap=overlap, blend=1)


@pytest.fixture(scope="session")
def tb() -> Path:
    return _build()


@pytest.fixture(scope="session")
def tb_ovl() -> Path:
    return _build(overlap=board_soc.PEREGRINE_FRESCO.fresco_overlap)


def _ok(r: object, frames: list[int]) -> None:
    assert r.returncode == 0, r.stdout + r.stderr  # type: ignore[attr-defined]  # CompletedProcess
    assert r.stdout.count("-> MATCH") == len(frames)  # type: ignore[attr-defined]


def test_peregrine_blends_and_kestrel_does_not() -> None:
    assert board_soc.PEREGRINE_BLEND.fresco_blend and not board_soc.KESTREL_V13_ASTRO.fresco_blend


def test_the_blend_scenario_exercises_every_mode_span_and_the_key() -> None:
    d, frames = _source("s:blend")
    seen = set().union(*(rv.video_cover.cover(d, f) for f in frames))
    assert COVER <= seen, f"s:blend no longer exercises {sorted(COVER - seen)}"
    assert {"mode_medium_overscan", "mode_fullscreen"} <= seen  # plane 2's two full spans, a frame each


@pytest.mark.parametrize("key", KEYS)
def test_the_machines_own_picture_is_vmixs(key: str) -> None:
    d, frames = _source(key)
    video_rtl.video_mix.mix(d, frames)
    for f in frames:
        if not (d / f"f{f}.mpic").exists():  # no plane enabled: the loader shows the PFB, not a mix
            continue
        pic, mix = (d / f"f{f}.mpic").read_bytes(), (d / f"f{f}.mix").read_bytes()
        rgb = bytes(b for i, b in enumerate(pic) if i % 4 != 3)
        assert rgb == mix, f"{key} frame {f}: the machine's mixer differs from vmix"


@pytest.mark.parametrize("fuse", [False, True], ids=["bg", "fused"])
@pytest.mark.parametrize("key", KEYS)
def test_a_blend_build_matches_the_machine(tb: Path, key: str, fuse: bool) -> None:
    d, frames = _source(key)
    _ok(video_rtl.replay(tb, d, frames, fuse=fuse), frames)


@pytest.mark.parametrize("key", ["s:blend", "union_intro", "s:alpha", "s:truecolor", "s:worst"])
def test_an_overlapped_blend_build_matches_the_machine_line_major(tb_ovl: Path, key: str) -> None:
    d, frames = _source(key)
    _ok(video_rtl.replay(tb_ovl, d, frames, fuse=True), frames)
    if key == "s:truecolor":  # as ONE forced group it DIFFERs on KESTREL's RTL too (test_rtl_video_overlap.py LM_KEYS)
        return
    _ok(video_rtl.replay(tb_ovl, d, frames, fuse=True, extra=("--line-major",)), frames)
    _ok(video_rtl.replay(tb_ovl, d, frames, fuse=True, extra=("--line-major", "--nopfb")), frames)


def test_blend_frames_against_hp_latency(tb_ovl: Path) -> None:
    d, frames = _source("s:blend")
    _ok(video_rtl.replay(tb_ovl, d, frames, timing=rv.HP_LATENCY, fuse=True), frames)


def test_kestrels_rtl_does_not_blend() -> None:
    d, frames = _source("s:blend")
    r = video_rtl.replay(video_rtl.build_tb(), d, frames)
    assert r.returncode != 0 and r.stdout.count("-> MATCH") < len(frames), r.stdout


def test_the_boot_probe_word_reads_back_only_on_a_blend_build(tb: Path) -> None:
    """cycles/bcaps.c writes REG_BLEND and reads FRESCO's word 0: a BLEND build answers it (RESOLUTION, NB_PLANES,
    BLEND as the machine left them), KESTREL's answers 0, so its firmware clears fresco_blend."""
    d, frames = _source("s:blend")
    _ok(video_rtl.replay(tb, d, frames, extra=("--readback0", "1")), frames)
    k = video_rtl.build_tb()
    _ok(video_rtl.replay(k, *_source("s:alpha"), extra=("--readback0", "0")), _source("s:alpha")[1])


def test_blended_frames_on_the_wire_are_the_machines_picture() -> None:
    d, frames = _source("s:blend")
    r = video_rtl.wire(_build(overlap=board_soc.PEREGRINE_FRESCO.fresco_overlap, out=True), rv.WIRE, d, frames)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "-> MATCH" in r.stdout


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
@pytest.mark.parametrize("mutant", MUTANTS, ids=[m["id"] for m in MUTANTS])
def test_a_broken_blend_rule_is_caught(mutant: dict) -> None:
    name, file, old, new, key = (mutant[k] for k in ("id", "file", "old", "new", "catch"))
    work = FPGA / "build" / "tests" / "mutants" / name
    shutil.rmtree(work, ignore_errors=True)
    shutil.copytree(video_rtl.RTL, work / "rtl")
    text = (work / "rtl" / file).read_text()
    assert text.count(old) == 1, f"{name}: the text to break is not unique in {file}"
    (work / "rtl" / file).write_text(text.replace(old, new))
    exe = _build(mutant.get("overlap", 0), work / "rtl", work)
    d, frames = _source(key)
    r = video_rtl.replay(exe, d, frames, fuse=bool(mutant.get("fuse")), extra=tuple(mutant.get("extra", ())))
    assert r.returncode != 0, f"{name} went unnoticed on {key}:\n{r.stdout}"
