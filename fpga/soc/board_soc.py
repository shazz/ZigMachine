"""A board's release SoC: what `make BOARD=<board> bitstream` builds (repo reorg Part B2).

One RTL tree, one set of parameters per board (soc/boards.py `Board.soc`). `--release` on
soc.zigmachine_soc makes them the parser's defaults, so an explicit flag still wins (`SOC_ARGS`); every
other build (soc-z7, soc-dev, hp_sim, tools/soc_util.py) keeps the parser's own defaults, as before.

What a parameter can be is what the SoC already plumbs as an option. The sizes the 7010 squeezed live in
the two vexgen netlists (ZIGGY: I$/D$ size and ways, the f32 FPU, ZM-X; BARD: its D$, the dynamic branch
predictor, its FPU) and in the HP-port options. Not parameters yet (each is an RTL or ABI change): the
number of FRESCO planes and its line buffers, CHISEL's internal options, the 32 MiB cart window.
"""

from __future__ import annotations

from dataclasses import dataclass, replace
from pathlib import Path
from typing import Final

FPGA: Final = Path(__file__).resolve().parent.parent
VEXGEN: Final = FPGA / "build/vexgen"
READS: Final = ("base", "fast", "prefetch")  # soc/zm_board_mem.py READ_MODES
DIRECTIVES: Final = ("default", "explore", "closure", "fit", "fit_timing", "fit_netdelay", "perf")  # soc/zm_z7.py


class BoardSocError(ValueError):
    pass


# ZIGGY's D$ geometries with a netlist (fpga/Makefile vexgen-zmx / vexgen-peregrine), KiB -> ways. The
# line stays 32 bytes (the refill path and cycles/bdinval.h's BDI_LINE assume it).
DCACHES: Final = {16: (2,), 32: (2, 4), 64: (4,)}


def ziggy_core(dcache_kib: int = 16, dcache_ways: int = 2, zmx2: bool = False, zmx3: bool = False) -> str:
    """ZIGGY's vexgen netlist for a D$ geometry and ZM-X v2 / v3 (R85): the 16 KiB I$, the FPU, ZM-X with
    the result bypassed from EXECUTE are in every one. The defaults are KESTREL v1.3's own core.
    v3 (the RGB565 ops) comes with v2 (vexgen `zmx3`), named Zmx23 so boards.mk's Zmx2 gate holds; it is
    built for the 32 KiB 4-way D$ only. A core with no netlist is an error, never another core."""
    if dcache_ways not in DCACHES.get(dcache_kib, ()):
        raise BoardSocError(f"ZIGGY D$ {dcache_kib} KiB {dcache_ways}-way: no netlist (one of {DCACHES})")
    if zmx3 and (dcache_kib, dcache_ways) != (32, 4):
        raise BoardSocError(f"ZM-X v3: built for the 32 KiB 4-way D$ only, not {dcache_kib} KiB {dcache_ways}-way")
    zmx = "23" if zmx3 else "2" if zmx2 else ""
    return f"VexRiscv_I16w2D{dcache_kib}w{dcache_ways}SealFpuZmx{zmx}E.v"


@dataclass(frozen=True)
class SocParams:
    cpu_core: str  # ZIGGY's vexgen netlist, in build/vexgen/: its caches, FPU and ZM-X are in the core
    sound_core: str  # BARD's netlist, in build/vexgen/
    blit: bool = True  # CHISEL on HP2
    sound_cpu: bool = True  # BARD, sharing HP3 with the PCM reader
    posted: int = 8  # ZIGGY's posted-store buffer on HP0 (0 = blocking)
    read_bypass: bool = False  # refills bypass the posted stores (soc/zm_hp_bypass.py)
    ziggy_reads: str = "prefetch"  # ZIGGY's refill path
    sys_mhz: float = 100.0  # ZIGGY and the bus
    comp_mhz: float = 125.0  # FRESCO's compositor
    vivado_directives: str = "fit_timing"  # the place/route set the board closes timing with
    astro: bool = False  # ASTROLABE's mailbox (soc/zm_astro.py): one RAMB36 + ~164 LUT, glass serves it
    fresco_overlap: int = 0  # FRESCO's overlapped pass (rtl/video/zm_video_comp.v OVERLAP): 0 = KESTREL's
    fresco_blend: bool = False  # FRESCO's blend modes + true-colour key (zm_video_comp.v BLEND, HW 1.22.0, R1): 0 = KESTREL's
    chisel_poly: bool = False  # CHISEL's POLY op (zm_blit POLY = 1, HW 1.21.0, R85 S2): ~+800 LUT, +5 DSP; 0 = KESTREL's
    vu1: bool = False  # VU1, the geometry core on HP2 beside CHISEL (soc/zm_vu.py, R85 phase C): 12 BRAM tiles; 0 = KESTREL's
    chisel_tri_pre: bool = False  # CHISEL's TRIANGLE edge step registered (zm_blit TRI_PRE = 1): the same clocks and pixels
    audio_pipe: bool = False  # CHORUS's PCM product and mix sums registered (zm_audio_soc PIPE = 1): the same samples

    def __post_init__(self) -> None:
        if self.ziggy_reads not in READS:
            raise BoardSocError(f"ziggy_reads {self.ziggy_reads!r}: one of {', '.join(READS)}")
        if self.vivado_directives not in DIRECTIVES:
            raise BoardSocError(f"vivado_directives {self.vivado_directives!r}: one of {', '.join(DIRECTIVES)}")
        if self.fresco_overlap not in (0, 1, 2, 3):
            raise BoardSocError(f"fresco_overlap {self.fresco_overlap}: 0..3 (zm_video_comp.v OVERLAP)")
        if self.posted < 0 or self.sys_mhz <= 0 or self.comp_mhz <= 0:
            raise BoardSocError(f"posted {self.posted}, sys {self.sys_mhz} MHz, comp {self.comp_mhz} MHz")

    @property
    def cpu_netlist(self) -> Path:
        return VEXGEN / self.cpu_core

    @property
    def sound_netlist(self) -> Path:
        return VEXGEN / self.sound_core

    def parser_defaults(self) -> dict[str, object]:
        """soc.zigmachine_soc's argument names -> this SoC's values (argparse set_defaults)."""
        return {
            "cpu_netlist": str(self.cpu_netlist),
            "sound_core": str(self.sound_netlist),
            "blit": self.blit,
            "sound_cpu": self.sound_cpu,
            "posted": self.posted,
            "no_read_bypass": not self.read_bypass,
            "ziggy_reads": self.ziggy_reads,
            "sys_mhz": self.sys_mhz,
            "comp_mhz": self.comp_mhz,
            "vivado_directives": self.vivado_directives,
            "astro": self.astro,
            "fresco_overlap": self.fresco_overlap,
            "chisel_poly": self.chisel_poly,
            "audio_pipe": self.audio_pipe,
            "chisel_tri_pre": self.chisel_tri_pre,
            "fresco_blend": self.fresco_blend,
            "vu1": self.vu1,
        }


# KESTREL v1.3's release SoC (2026-11-20, lut_diet bit_a): ZIGGY with the 16 KiB 2-way I$ and D$, the
# f32 FPU and ZM-X; BARD SndNdD16Dyn8Sx (D$ 16 KB, dynamic prediction); CHISEL; posted stores; prefetch
# refills. fit_timing: area synthesis, the only set that fits the 7010 (soc/zm_z7.py DIRECTIVES).
KESTREL_V13: Final = SocParams(
    cpu_core=ziggy_core(),  # VexRiscv_I16w2D16w2SealFpuZmxE.v
    sound_core="VexRiscv_SndNdD16Dyn8Sx.v",
)

# What KESTREL's card has run since 14 Nov 2026 (zigmachine.bit md5 19e0a36a, prototypes/kestrel_astro/,
# commit 1b557315): v1.3 plus ASTROLABE's mailbox, placed with `fit` because v1.3's fit_timing could not
# place the mailbox's FFs at 100 % slices (that build's vivado_fit_timing_FAILED_place.log). Its CSR map
# and Vivado script are what this table elaborates (28 Nov, tests/test_board_soc.py).
KESTREL_V13_ASTRO: Final = replace(KESTREL_V13, astro=True, vivado_directives="fit")

# PEREGRINE's sys-clock candidates (R85, 28 Nov): KESTREL's SoC with sys on the next PLL steps. comp 125,
# pix 40 and pix5x 200 MHz fix the PLL's VCO at 1 GHz, so sys is 1000/N MHz (soc/zm_clock.py): N = 9 is
# 111.1 MHz, N = 8 is 125 (= comp: soc/zm_z7.py Z7CRG then makes them ONE clock). 112.5 is not on it.
PEREGRINE_SYS111: Final = replace(KESTREL_V13_ASTRO, sys_mhz=1000 / 9)
PEREGRINE_SYS125: Final = replace(KESTREL_V13_ASTRO, sys_mhz=125.0)

# PEREGRINE's ZIGGY (R85 improvement 3, 28 Nov; docs/hardware/boards/PEREGRINE.md): D$ 32 KiB 4-way + ZM-X v2, at
# 100 MHz (sys WNS +0.548) and at the card's 111.1 MHz (+0.121). Not the release until the board plan passes.
PEREGRINE_ZIGGY: Final = replace(KESTREL_V13_ASTRO, cpu_core=ziggy_core(32, 4, zmx2=True))
PEREGRINE_ZIGGY_SYS111: Final = replace(PEREGRINE_ZIGGY, sys_mhz=1000 / 9)

# PEREGRINE's f64 (R85 improvement 5, docs/hardware/boards/PEREGRINE_F64.md): improvement 3's ZIGGY with RV32D
# (vexgen `double,fpupipe,roundpipe`) and BARD with the f32 FPU and a 32 KB D$. 100 MHz only: sys WNS +0.090
# (build C); f64 does not close at 111.1 with the stock FpuCore. PEREGRINE_BARD_FPU_SYS111: the BARD half alone.
PEREGRINE_F64: Final = replace(
    PEREGRINE_ZIGGY, cpu_core="VexRiscv_I16w2D32w4SealFpuDZmx2EPR.v", sound_core="VexRiscv_SndNdD32Dyn8SxFpu.v"
)
PEREGRINE_BARD_FPU_SYS111: Final = replace(PEREGRINE_ZIGGY_SYS111, sound_core="VexRiscv_SndNdD32Dyn8SxFpu.v")

# f64 at the card's 111.1 MHz (R85, 29 Nov, docs/hardware/boards/PEREGRINE_F64.md "111.1 MHz"): ZIGGY EPRF (EPR with the
# D$ way mux registered, FpuCore's zero-latency cuts, f32 fdiv/fsqrt at the f32 core's 21/32 cycles), BARD with the
# f32 FPU on KESTREL's 16 KiB D$ (Matt, 29 Nov: the 32 KiB D$ gained nothing on the board and the 3D pipeline wants
# the BRAM), CHORUS's PIPE, and the `perf` directives (the 7020 is ~40 % LUT: timing synthesis, not fit's area one).
PEREGRINE_BARD16_FPU_SYS111: Final = replace(PEREGRINE_ZIGGY_SYS111, sound_core="VexRiscv_SndNdD16Dyn8SxFpu.v")
PEREGRINE_F64_SYS111: Final = replace(
    PEREGRINE_BARD16_FPU_SYS111,
    cpu_core="VexRiscv_I16w2D32w4SealFpuDZmx2EPRF.v",
    audio_pipe=True,
    chisel_tri_pre=True,
    vivado_directives="perf",
)

# PEREGRINE's cheaper FRESCO plane (R85 improvement 4, 28 Nov): KESTREL's SoC with the compositor's
# OVERLAP = 3 (rtl/video/zm_video_comp.v): the mix sweeps behind the paint, and a CLEAR fill is lazy.
# The RTL replay measures a grouped plane line at max(paint, mix) instead of the sum, and no fill
# (docs/hardware/boards/PEREGRINE.md "A cheaper FRESCO plane").
PEREGRINE_FRESCO: Final = replace(KESTREL_V13_ASTRO, fresco_overlap=3)
PEREGRINE_FRESCO_SYS111: Final = replace(PEREGRINE_SYS111, fresco_overlap=3)
# R85 improvement 6, phase B (29 Nov): CHISEL with the POLY op (S2: convex polygons scan-converted in the blitter,
# zm_blit POLY = 1; docs/hardware/studies/PEREGRINE_3D_PHASE_B.md). Not PEREGRINE's default until the board
# firmware clears capability bit 8 on bitstreams without it (docs/hardware/ABI_RULES.md section 5).
PEREGRINE_SYS111_POLY: Final = replace(PEREGRINE_SYS111, chisel_poly=True)
# R85 improvement 6 phase C (29 Nov): VU1 beside CHISEL POLY (docs/hardware/studies/PEREGRINE_VU.md). Not a default yet.
PEREGRINE_SYS111_VU: Final = replace(PEREGRINE_SYS111_POLY, vu1=True)

# The combined candidates (lead, 29 Nov, for the board test of improvements 3-6 together):
# 111.1 MHz without f64 (f64 does not close there): improvement 3's ZIGGY + BARD's FPU/D$ + the FRESCO overlap + POLY;
# 100 MHz with everything (improvement 5's f64 ZIGGY + BARD, FRESCO overlap, POLY).
PEREGRINE_ALL_SYS111: Final = replace(PEREGRINE_BARD_FPU_SYS111, fresco_overlap=3, chisel_poly=True)
PEREGRINE_ALL_F64: Final = replace(PEREGRINE_F64, fresco_overlap=3, chisel_poly=True)
# Everything at 111.1 MHz, f64 included (builds s2/s3 of PEREGRINE_F64.md "111.1 MHz"), and the same without f64.
PEREGRINE_ALL_F64_SYS111: Final = replace(PEREGRINE_F64_SYS111, fresco_overlap=3, chisel_poly=True)
PEREGRINE_ALL_SYS111_PERF: Final = replace(
    PEREGRINE_BARD16_FPU_SYS111,
    fresco_overlap=3,
    chisel_poly=True,
    audio_pipe=True,
    chisel_tri_pre=True,
    vivado_directives="perf",
)


# R85 improvement 7a (29 Nov, "true colour first-class"): FRESCO's blend modes (ALPHA / ADD / SUB / MUL a plane)
# and the true-colour key (R1, HW 1.22.0; docs/hardware/HW_API.md "Blend modes"), on KESTREL's SoC and on the
# 111.1 MHz combination. Candidates: soc/boards.py's release pointer does not move.
PEREGRINE_BLEND: Final = replace(KESTREL_V13_ASTRO, fresco_blend=True)
PEREGRINE_ALL_BLEND_SYS111: Final = replace(PEREGRINE_ALL_SYS111, fresco_blend=True)

# R85 improvement 7a (29 Nov, "first-class true colour"): PEREGRINE_ALL_SYS111 with ZIGGY's ZM-X v3 RGB565 ops
# (add565s/sub565s/avg565/scale565, vexgen `zmx3`: the same core plus ZmX3Plugin). The FRESCO blend modes join it.
PEREGRINE_ALL_ZMX3_SYS111: Final = replace(PEREGRINE_ALL_SYS111, cpu_core=ziggy_core(32, 4, zmx3=True))
# The one 7a bit (29 Nov): both halves of 7a on the 111.1 MHz combination.
PEREGRINE_ALL_7A_SYS111: Final = replace(PEREGRINE_ALL_ZMX3_SYS111, fresco_blend=True)
# 5 + 7a in one bit (29 Nov): PEREGRINE_ALL_F64_SYS111 (EPRF f64 ZIGGY, BARD D16 FPU, PIPE, TRI_PRE, `perf`) with
# ZM-X v3 in the same ZIGGY (vexgen `vexgen-peregrine-f64-zmx3`) and the FRESCO blend modes. Caps 7, 8, 10; table 1.30.
PEREGRINE_ALL_F64_TC7A_SYS111: Final = replace(
    PEREGRINE_ALL_F64_SYS111, cpu_core="VexRiscv_I16w2D32w4SealFpuDZmx23EPRF.v", fresco_blend=True
)
# ...with VU1 on HP2 beside CHISEL (R85 phase C, docs/hardware/studies/PEREGRINE_VU.md): caps 7, 8, 9, 10 with a ZM_VU=1
# system image; table 1.31. The VU's core is VexRiscv_VuD16Dyn8SxZmxT.v (make vexgen-vu).
PEREGRINE_ALL_F64_TC7A_VU_SYS111: Final = replace(PEREGRINE_ALL_F64_TC7A_SYS111, vu1=True)
