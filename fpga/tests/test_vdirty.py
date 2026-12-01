"""The board's dirty-line planner (cycles/vdirty.h), proven natively (host/vdirty_main.c): every
frame the picture the board would keep, where only the lines the planner did not skip are
composited again, is compared whole with a full composite of the same frame. Zero rows may
differ. The carts cover what the planner must see: plane rows (scroll), palettes (joust), the
background and BEAM lines (union_intro, dhs_0pxl0reg), a copper on the top plane (tutorial),
several planes (empire), the GEM pointer drawn over each picture (gem, ZM_VD_CURSOR=1).

The board only plans while planning pays (cycles/vadapt.h): with ZM_VD_ADAPT=1 the proof runs
that bypass on a cost model, and it must engage where nothing can be skipped (medium_overscan,
whose rows are all compared and all new), stay out of the way where most lines are skipped
(gem), and never cost a mismatch across the switches. A plane whose list opens with a PALREF (such
lists always count as changed) has its covered lines new and its rows uncompared, so the plan costs
nothing there; a frame of only such planes (vdirty.h vd_uncompared) is planned without vadapt and
never timed: mpp_truecolor's borders skip in every mode, tcb_colorshock (overscan) is never probed.
So is a frame with no plane (vd_untimed): dhs_0pxl0reg is never bypassed.

Break tests (ZM_RTL_BREAK=1): each VD_BREAK mutant forgets one input, and the proof must then
find a skipped row that a full composite paints differently."""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import pytest
from host_make import lock_argv  # noqa: E402

FPGA = Path(__file__).resolve().parent.parent
FRAMES = "300"
CARTS = ["scroll", "joust", "union_intro", "dhs_0pxl0reg", "ancool", "empire", "gem"]
LINE = re.compile(
    r"VDIRTY \S+ frames \d+ lines (\d+) skipped (\d+) unknown \d+ moved (\d+) bypassed (\d+) mismatched (\d+) palref (\d+)"
    r" recskip (\d+)"
)


def proof(cart: str, mutant: str = "", adapt: bool = False) -> tuple[int, int, int, int, int, int]:
    """(lines, skipped, moved, mismatched, bypassed frames, frames planned with a PALREF plane) over FRAMES."""
    return proof_n(cart, FRAMES, mutant, adapt)


def proof_n(
    cart: str, frames: str, mutant: str = "", adapt: bool = False, calls: tuple[str, ...] = ()
) -> tuple[int, int, int, int, int, int]:
    """proof() over `frames` frames; `calls` are the host's --call FRAME:EXPORT:ARGS."""
    subprocess.run([*lock_argv(), "make", "-s", "memmap", "host-vdirty", f"CART={cart}", f"VD_BREAK={mutant}"], cwd=FPGA,
                   check=True, capture_output=True)  # fmt: skip
    binary = FPGA / f"build/host/{cart}/host_vdirty{'_' + mutant if mutant else ''}"
    env = dict(os.environ, ZM_VD_CURSOR="1" if cart == "gem" else "0", ZM_VD_ADAPT="1" if adapt else "0")
    argv = [str(binary), cart, frames, *(a for c in calls for a in ("--call", c))]
    out = subprocess.run(argv, env=env, capture_output=True, text=True, check=False)
    m = LINE.search(out.stdout)
    assert m, out.stdout + out.stderr
    assert mutant or m[7] == "0", f"{cart}: a skipped line holds a copper record ({m[7]})"  # vdirty_copper.h
    return int(m[1]), int(m[2]), int(m[3]), int(m[5]), int(m[4]), int(m[6])


@pytest.mark.parametrize("cart", CARTS)
def test_a_skipped_row_is_what_a_full_composite_paints(cart: str) -> None:
    lines, skipped, moved, bad, *_ = proof(cart)
    assert bad == 0 and moved == 0
    assert skipped > 0  # every one of these carts has lines to skip: the proof is not vacuous


@pytest.mark.parametrize("cart", ["tutorial", "fallen_angels", "union_l16", "tcb_colorshock"])
def test_copper_list_frames_skip_only_what_is_unchanged(cart: str) -> None:
    """Copper lists (HW 1.9.0, cycles/vdlist.h): a list compared word for word with last frame's;
    tcb_colorshock's PALREFs always count as changed, the others skip what did not change."""
    lines, skipped, moved, bad, *_ = proof(cart)
    assert bad == 0 and moved == 0 and lines > 0
    assert (skipped == 0) == (cart == "tcb_colorshock")


def test_a_redrawn_plane_skips_its_borders_uncompared() -> None:
    """fallen_angels redraws its plane every frame: it goes hot (vdirty.c plan_plane), its covered
    lines are new without being compared, and its 80 border lines a frame are still skipped."""
    lines, skipped, moved, bad, *_ = proof("fallen_angels")
    assert bad == 0 and moved == 0
    assert skipped >= 80 * (int(FRAMES) - 10)


BREAKS = [("ROWS", "scroll"), ("PAL", "joust"), ("BG", "union_intro"), ("BG", "dhs_0pxl0reg"),
          ("HANDLER", "ancool"), ("PICTURE", "scroll"), ("OVERDRAWN", "gem"),
          ("COPPER", "tutorial"), ("HOT", "scroll"), ("LBASE", "linebase_test")]  # fmt: skip
TC_FADE_VIEW = ("10:setShadeMode:7",)  # tc_test's key 8: the fade registers move, the pixels do not


def test_lbase_lists_are_redrawn_every_frame() -> None:
    """linebase_test (HW 1.10.0): its phase B plane's list LBASEs every line onto rows the CPU draws
    in, outside the rows FB_BASE names; the list never changes, so only the LBASE rule (vdlist.h:
    uncompared, always changed) keeps those lines from being skipped. Phase A is overscan (UNKNOWN)."""
    lines, skipped, moved, bad, *_ = proof("linebase_test")
    assert bad == 0 and moved == 0 and lines > 0


def test_a_truecolor_plane_skips_only_unchanged_lines() -> None:
    """mpp_truecolor's mode 3 (from frame 961) is one RGB565 plane (HW 1.15.0): the planner
    compares its 640-byte lines (cycles/vdrow.h K_TC) and skips the unchanged ones exactly."""
    lines, skipped, moved, bad, *_ = proof_n("mpp_truecolor", "1100")
    assert bad == 0 and moved == 0
    before = proof_n("mpp_truecolor", "960")[1]  # modes 1 and 2
    assert skipped - before > (1100 - 961) * 260  # nearly every line of the 565 frames: 38,920 of 39,200


def test_a_truecolor_fade_moves_lines_whose_bytes_do_not() -> None:
    """tc_test's FADE view (HW 1.16.0): every frame the plane's fade registers change and no byte
    its lines fetch does; the plane's geometry (vdrow.h pcfg.fade) carries them, so no faded line
    is skipped, and the plain stretch of the cycle (192..255) skips again."""
    lines, skipped, moved, bad, *_ = proof_n("tc_test", "300", calls=TC_FADE_VIEW)
    assert bad == 0 and moved == 0
    assert skipped > 0  # the cycle's plain frames


# PLANES LAB, four planes (key 4), its plane 1's blend mode cycled every 20 frames (key t): the planes are
# rebuilt with the same bytes, only REG_BLEND moves (HW 1.22.0).
BLEND_VIEW = ("2:key:52", *(f"{f}:key:116" for f in range(20, 300, 20)))


def test_a_blend_mode_change_moves_lines_whose_bytes_do_not() -> None:
    """The plane geometry (vdrow.h pcfg.blend) carries the BLEND nibble: no line a mode change moves is
    skipped against the machine's own mixer picture, and the static frames between changes skip again."""
    lines, skipped, moved, bad, *_ = proof_n("planes_lab", "300", calls=BLEND_VIEW)
    assert bad == 0 and moved == 0
    assert skipped > 0


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_forgotten_blend_mode_is_caught() -> None:
    assert proof_n("planes_lab", "300", "BLEND", calls=BLEND_VIEW)[3] > 0


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_forgotten_fade_is_caught() -> None:
    assert proof_n("tc_test", "300", "FADE", calls=TC_FADE_VIEW)[3] > 0


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
@pytest.mark.parametrize(("mutant", "cart"), BREAKS)
def test_a_forgotten_input_is_caught(mutant: str, cart: str) -> None:
    assert proof(cart, mutant)[3] > 0


def test_the_plan_is_bypassed_where_it_cannot_pay() -> None:
    lines, skipped, moved, bad, bypassed, _ = proof("medium_overscan", adapt=True)
    assert bad == 0
    assert bypassed >= int(FRAMES) * 9 // 10  # one probe every VA_OFF_FRAMES, the rest bypassed


def test_the_plan_stays_on_where_it_pays() -> None:
    lines, skipped, moved, bad, bypassed, _ = proof("gem", adapt=True)
    assert bad == 0
    assert bypassed < 16 and skipped > lines * 9 // 10  # the first OFF frames, then planned


MPP_FRAMES = "1500"  # mpp_truecolor's modes switch every 480 frames: 1, 1 and 4 planes, then the next picture


def test_palref_planes_skip_their_borders_uncompared() -> None:
    """mpp_truecolor (modes 0-2 and 4): every plane's list opens with a PALREF. Its covered lines are new, its rows
    uncompared, and its 80 border lines a frame skip in every mode and across the switches; the
    frames are planned without vadapt (none bypassed: a 1 -> 4 plane switch reads as no slow window)."""
    for adapt in (False, True):
        out = proof_n("mpp_truecolor", MPP_FRAMES, adapt=adapt)
        lines, skipped, moved, bad, bypassed, palref = out
        assert bad == 0 and moved == 0
        assert skipped >= 80 * (int(MPP_FRAMES) - 10) 
        # mode 3 (frames 960..1439) is one RGB565 plane, no PALREF list (d80aeaa9, HW 1.15.0): its 480 frames are
        # planned by the ordinary rules (279 of 280 lines skip there), every other frame carries a PALREF plane.
        # The PALREF frames are never bypassed; vadapt starts that window with its VA_FIRST_OFF (8) bypassed frames.
        assert bypassed <= (8 if adapt else 0)
        assert palref == int(MPP_FRAMES) - 480


def test_palref_frames_that_cannot_skip_are_not_probed() -> None:
    """tcb_colorshock: one overscan plane with a PALREF list. Nothing can skip, and its frames are
    planned without vadapt (vd_uncompared), so no probe ever costs it a frame."""
    lines, skipped, moved, bad, bypassed, palref = proof("tcb_colorshock", adapt=True)
    assert bad == 0 and skipped == 0 and bypassed == 0


def test_comparable_lists_are_still_planned() -> None:
    """tutorial's zg.copper list (PAL words, no PALREF) is compared and its frames planned as before."""
    lines, skipped, moved, bad, bypassed, palref = proof("tutorial", adapt=True)
    assert bad == 0 and palref == 0 and skipped > 0


def test_a_frame_with_no_plane_is_planned_without_vadapt() -> None:
    """dhs_0pxl0reg enables no plane: only its background is compared, so the plan always pays and its
    frames are never timed or bypassed, and it skips as much as it does without vadapt. (On PEREGRINE's
    overlapped FRESCO a full composite of one plane beat comparing it, vadapt went OFF, and the OFF hold
    then composited every line of the bench's no-plane frames: fr.static.p0 106 K -> 403 K sys, R85.)"""
    plain = proof("dhs_0pxl0reg")
    adapt = proof("dhs_0pxl0reg", adapt=True)
    assert adapt[3] == 0 and adapt[4] == 0
    assert adapt[1] == plain[1] > 0


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_forgotten_no_plane_rule_is_caught() -> None:
    """VD_BREAK_NOPLANE: no-plane frames go back to vadapt, which bypasses its first frames."""
    lines, skipped, moved, bad, bypassed, palref = proof("dhs_0pxl0reg", "NOPLANE", adapt=True)
    assert bypassed > 0 and skipped < proof("dhs_0pxl0reg")[1]


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_forgotten_palref_rule_is_caught() -> None:
    """VD_BREAK_PALREF: the rule never sees a PALREF, so mpp_truecolor's rows are compared, its frames
    go back to vadapt, and the plan, which cannot pay, is bypassed: the borders stop skipping."""
    lines, skipped, moved, bad, bypassed, palref = proof_n("mpp_truecolor", MPP_FRAMES, "PALREF", adapt=True)
    assert palref == 0 and bypassed > 0
    # the RGB565 window (no PALREF) skips its lines either way, so compare with the unbroken run's skips
    assert skipped < proof_n("mpp_truecolor", MPP_FRAMES, adapt=True)[1]


def copper_case(mutant: str = "") -> tuple[int, int, int]:
    """host/vdirty_copper_test.c: (exit code, skipped lines, skipped lines holding a record)."""
    subprocess.run([*lock_argv(), "make", "-s", "host-vdcopper", f"VD_BREAK={mutant}"], cwd=FPGA, check=True, capture_output=True)
    binary = FPGA / f"build/host/vdcopper/host_vdcopper{'_' + mutant if mutant else ''}"
    out = subprocess.run([str(binary)], capture_output=True, text=True, check=False)
    m = re.search(r"VDCOPPER skipped (\d+) recskip (\d+)", out.stdout)
    assert m, out.stdout + out.stderr
    return out.returncode, int(m[1]), int(m[2])


def test_a_line_holding_a_copper_record_is_never_skipped() -> None:
    """A static list (HSCROLL records on lines 100 and 150) over a static picture, a row below them
    changing every frame: the static lines skip, the record lines never (the board's copper applies
    a record only in its line's pass and stops the list at a record for a line already passed)."""
    rc, skipped, recskip = copper_case()
    assert rc == 0 and recskip == 0
    assert skipped > 80 * 10  # the proof is not vacuous: covered lines skip too


@pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")
def test_a_forgotten_record_rule_is_caught() -> None:
    """VD_BREAK=RECORDS: the planner skips the record lines, and the case counts them."""
    rc, _, recskip = copper_case("RECORDS")
    assert rc == 1 and recskip > 0

