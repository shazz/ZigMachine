"""soc/zm_clock.py and its users (R85): the board PLL's sys steps, the true clock behind an integer Hz,
and the audio core's rates of it (soc/zm_audio_soc.py)."""

from __future__ import annotations

from fractions import Fraction

import pytest

from soc import board_soc
from soc.zm_audio_soc import rates
from soc.zm_clock import ClockError, exact_hz, pll_exact

BOARD = {"comp": 125_000_000, "pix": 40_000_000, "pix5x": 200_000_000}


def test_an_integer_hz_reads_as_the_pll_output_it_was_rounded_from() -> None:
    assert exact_hz(111_111_111) == Fraction(10**9, 9)
    assert exact_hz(142_857_142) == Fraction(10**9, 7)
    assert exact_hz(100_000_000) == 100_000_000 and exact_hz(50_000_000) == 50_000_000


def test_an_integer_hz_far_from_any_small_fraction_stays_itself() -> None:
    assert exact_hz(100_000_123) == 100_000_123


@pytest.mark.parametrize("mhz", [100.0, 1000 / 9, 125.0, 1000 / 7])
def test_the_board_pll_makes_every_1000_over_n_sys_exact(mhz: float) -> None:
    assert pll_exact(50_000_000, {"sys": int(mhz * 1e6), **BOARD}) == 1_000_000_000


@pytest.mark.parametrize("mhz", [112.5, 110.0, 80.0, 105.0])
def test_a_sys_clock_off_the_pll_grid_is_refused_not_rounded(mhz: float) -> None:
    with pytest.raises(ClockError, match="sys: 1000/N MHz"):
        pll_exact(50_000_000, {"sys": int(mhz * 1e6), **BOARD})


def test_80_mhz_is_fine_when_comp_follows_it() -> None:
    assert pll_exact(50_000_000, {"sys": 80_000_000, "comp": 80_000_000, "pix": 40_000_000}) == 1_600_000_000


def test_kestrels_rates_are_unchanged() -> None:
    assert rates(100_000_000) == {"p_SR_INC": 441, "p_SR_MOD": 1_000_000, "p_YM_INC": 1, "p_YM_MOD": 50}


def test_the_audio_rates_of_111_mhz_are_of_one_ghz_over_nine_not_its_rounding() -> None:
    r = rates(111_111_111)
    assert r == {"p_SR_INC": 3969, "p_SR_MOD": 10_000_000, "p_YM_INC": 9, "p_YM_MOD": 500}
    assert Fraction(r["p_SR_INC"], r["p_SR_MOD"]) * Fraction(10**9, 9) == 44_100


def test_the_audio_rates_of_125_mhz() -> None:
    assert rates(125_000_000) == {"p_SR_INC": 441, "p_SR_MOD": 1_250_000, "p_YM_INC": 2, "p_YM_MOD": 125}


def test_a_ym_modulus_past_the_24_bit_accumulator_is_refused() -> None:
    with pytest.raises(ValueError, match="no exact"):
        rates(100_000_123)  # YM = 2e6 / 100,000,123: a 27-bit modulus


@pytest.mark.parametrize("soc", [board_soc.PEREGRINE_SYS111, board_soc.PEREGRINE_SYS125])
def test_the_peregrine_candidates_are_kestrels_soc_but_for_sys(soc: board_soc.SocParams) -> None:
    import dataclasses

    assert dataclasses.replace(soc, sys_mhz=100.0) == board_soc.KESTREL_V13_ASTRO
    pll_exact(50_000_000, {"sys": int(soc.sys_mhz * 1e6), **BOARD})
