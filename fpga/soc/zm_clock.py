"""The board PLL's clocks as exact numbers (R85: a sys clock above 100 MHz on PEREGRINE).

The SoC carries every clock as an integer Hz (LiteX's `clk_freq`, `soc.sys_clk_freq`). That is exact
at 100 or 125 MHz, but the PLL's other steps are not whole numbers of Hz: its VCO is 1 GHz when comp
(125), pix (40) and pix5x (200 MHz) are exact, so sys is 1 GHz / N, and N = 9 is 111.111... MHz. Two
things must then use the TRUE clock, not its rounding:

- the audio core's sample strobe and YM clock (soc/zm_audio_soc.py `rates`): exact fractions of sys,
  or the music's pitch drifts from the browser's;
- the PLL itself: a request LiteX can only meet within its 1 % margin is a different clock from the one
  the SoC's arithmetic assumes. `pll_exact` refuses it instead (112.5 MHz is not on this PLL).
"""

from __future__ import annotations

from fractions import Fraction

OSC_HZ = 50_000_000  # the Z7-Lite's PL oscillator (soc/zm_z7.py --osc-hz)
VCO_HZ = (800_000_000, 1_600_000_000)  # PLLE2, -1 speed grade (DS187)
PFD_MIN_HZ = 19_000_000
OUT_DIVIDE = range(1, 129)  # PLLE2 CLKOUT*_DIVIDE
MULT = range(2, 65)  # CLKFBOUT_MULT
MAX_DEN = 1000  # a PLL output in MHz is VCO / N, VCO a multiple of 25 MHz: denominator <= 128


class ClockError(ValueError):
    pass


def exact_hz(hz: int) -> Fraction:
    """The clock an integer `hz` was rounded from: the MHz fraction with a denominator up to MAX_DEN
    within 1 Hz of it (1 GHz / 9 for 111,111,111), else `hz` itself (it was exact)."""
    mhz = Fraction(hz, 1_000_000).limit_denominator(MAX_DEN)
    true = mhz * 1_000_000
    return true if abs(true - hz) < 1 else Fraction(hz)


def pll_exact(osc_hz: int, outputs: dict[str, int]) -> int:
    """The VCO (Hz) at which every output in `outputs` (name -> integer Hz, rounded as exact_hz reads
    it) is an exact integer divide; ClockError, naming the outputs, when no PLLE2 setting has one."""
    want = {name: exact_hz(hz) for name, hz in outputs.items()}
    for div in range(1, osc_hz // PFD_MIN_HZ + 1):
        for mult in reversed(MULT):
            vco = Fraction(osc_hz * mult, div)
            if not VCO_HZ[0] <= vco <= VCO_HZ[1]:
                continue
            if all((vco / f).denominator == 1 and int(vco / f) in OUT_DIVIDE for f in want.values()):
                return int(vco)
    text = ", ".join(f"{n} {float(f) / 1e6:.4f} MHz" for n, f in want.items())
    raise ClockError(f"no PLL setting from {osc_hz / 1e6:g} MHz makes {text} exact (sys: 1000/N MHz)")
