"""soc/board_soc.py + soc.zigmachine_soc --release: each board's release SoC from one table (R41 B2)."""

from __future__ import annotations

import dataclasses

import pytest
from host_make import FPGA, make_host

if not (FPGA / "gen" / "memmap.py").exists():  # a clean tree (the gate's): soc.zigmachine_soc imports gen/
    make_host("memmap")

from soc import board_soc, boards  # noqa: E402  (after gen/ exists)
from soc.board_soc import BoardSocError, SocParams  # noqa: E402
from soc.zigmachine_soc import parse_args  # noqa: E402

# KESTREL v1.3's flags as fpga/boards/microphase_z7_7010/board.mk held them before B2 (BOARD_SOC_FLAGS)...
OLD_FLAGS = (
    "--blit --sound-cpu --posted 8 --no-read-bypass --ziggy-reads prefetch "
    "--cpu-netlist {cpu} --sound-core {snd} --vivado-directives fit_timing"
)
# ...and what KESTREL's card has run since 14 Nov (prototypes/kestrel_astro/, md5 19e0a36a): v1.3 + the mailbox,
# placed with `fit` (fit_timing failed to place it at 100 % slices).
BOARD_FLAGS = OLD_FLAGS.replace("fit_timing", "fit") + " --astro"
KEYS = ("cpu_netlist", "sound_core", "blit", "sound_cpu", "posted", "no_read_bypass", "ziggy_reads",
        "sys_mhz", "comp_mhz", "vivado_directives", "astro", "fresco_overlap", "fresco_blend")  # fmt: skip


def _ns(argv: list[str]) -> dict[str, object]:
    return {k: getattr(parse_args(argv), k) for k in KEYS}


@pytest.mark.parametrize("board", sorted(boards.BOARDS))
def test_release_gives_each_board_exactly_the_soc_kestrels_card_runs(board: str) -> None:
    soc = boards.get(board).soc
    flags = BOARD_FLAGS.format(cpu=soc.cpu_netlist, snd=soc.sound_netlist).split()

    assert _ns(["--target", "z7", "--board", board, "--release"]) == _ns(["--target", "z7", *flags])


def test_the_board_soc_is_v13_plus_the_mailbox_and_nothing_else() -> None:
    v13 = board_soc.KESTREL_V13
    assert board_soc.KESTREL_V13_ASTRO == dataclasses.replace(v13, astro=True, vivado_directives="fit")
    assert not v13.astro and v13.parser_defaults()["astro"] is False


def test_without_release_the_parser_defaults_are_unchanged() -> None:
    args = parse_args(["--target", "z7", "--board", "kestrel"])
    assert (args.blit, args.sound_cpu, args.cpu_netlist, args.sound_core) == (False, False, None, None)
    assert (args.no_read_bypass, args.vivado_directives, args.astro) == (False, "default", False)


def test_an_explicit_flag_still_wins_over_the_release_default() -> None:
    args = parse_args(["--target", "z7", "--board", "peregrine", "--release", "--posted", "4"])
    assert args.posted == 4 and args.blit


def test_peregrine_starts_with_kestrels_soc() -> None:
    assert boards.get("peregrine").soc == boards.get("kestrel").soc == board_soc.KESTREL_V13_ASTRO



def test_peregrines_fresco_moves_only_the_compositors_overlap() -> None:
    """R85 improvement 4: the candidate is KESTREL's SoC (and the 111.1 MHz one) with OVERLAP 3."""
    assert board_soc.KESTREL_V13_ASTRO.fresco_overlap == 0
    assert board_soc.PEREGRINE_FRESCO == dataclasses.replace(board_soc.KESTREL_V13_ASTRO, fresco_overlap=3)
    assert board_soc.PEREGRINE_FRESCO_SYS111 == dataclasses.replace(board_soc.PEREGRINE_SYS111, fresco_overlap=3)
    args = parse_args(["--target", "z7", "--board", "peregrine", "--release", "--fresco-overlap", "3"])
    assert args.fresco_overlap == 3 and args.blit


def test_peregrines_f64_at_111_mhz_moves_the_cores_the_audio_stage_and_the_directives() -> None:
    """R85 (29 Nov): f64 at the card's clock is the EPRF ZIGGY, BARD's FPU on KESTREL's D$, CHORUS's PIPE, `perf`."""
    soc = board_soc.PEREGRINE_ALL_F64_SYS111
    assert soc.sys_mhz == 1000 / 9 and soc.audio_pipe and soc.chisel_tri_pre and soc.vivado_directives == "perf"
    assert soc.cpu_core == "VexRiscv_I16w2D32w4SealFpuDZmx2EPRF.v" and soc.sound_core == "VexRiscv_SndNdD16Dyn8SxFpu.v"
    assert soc.fresco_overlap == 3 and soc.chisel_poly
    assert not board_soc.KESTREL_V13_ASTRO.chisel_tri_pre and board_soc.PEREGRINE_ALL_SYS111_PERF.chisel_tri_pre
    assert not board_soc.KESTREL_V13_ASTRO.audio_pipe and board_soc.KESTREL_V13_ASTRO.vivado_directives == "fit"
    assert board_soc.PEREGRINE_ALL_SYS111_PERF.cpu_core == board_soc.PEREGRINE_ZIGGY.cpu_core
    args = parse_args(["--target", "z7", "--board", "peregrine", "--release", "--audio-pipe", "--vivado-directives", "perf"])
    assert args.audio_pipe and args.vivado_directives == "perf"
    with pytest.raises(SystemExit):
        parse_args(["--target", "z7", "--vivado-directives", "fastest"])


def test_peregrines_blend_moves_only_the_compositors_blend() -> None:
    """R85 improvement 7a: the candidates are KESTREL's SoC and the 111.1 MHz combination with BLEND."""
    assert not board_soc.KESTREL_V13_ASTRO.fresco_blend and not board_soc.PEREGRINE_ALL_SYS111.fresco_blend
    assert board_soc.PEREGRINE_BLEND == dataclasses.replace(board_soc.KESTREL_V13_ASTRO, fresco_blend=True)
    assert board_soc.PEREGRINE_ALL_BLEND_SYS111 == dataclasses.replace(board_soc.PEREGRINE_ALL_SYS111, fresco_blend=True)
    assert board_soc.PEREGRINE_ALL_7A_SYS111 == dataclasses.replace(board_soc.PEREGRINE_ALL_ZMX3_SYS111, fresco_blend=True)
    args = parse_args(["--target", "z7", "--board", "peregrine", "--release", "--fresco-blend"])
    assert args.fresco_blend and not parse_args(["--target", "z7", "--board", "peregrine", "--release"]).fresco_blend


def test_peregrines_f64_tc7a_is_the_f64_set_with_zmx3_and_blend() -> None:
    """5 + 7a in one bit: only ZIGGY's core (EPRF + ZM-X v3) and FRESCO's blend move from PEREGRINE_ALL_F64_SYS111."""
    soc, f64 = board_soc.PEREGRINE_ALL_F64_TC7A_SYS111, board_soc.PEREGRINE_ALL_F64_SYS111
    assert soc == dataclasses.replace(f64, cpu_core="VexRiscv_I16w2D32w4SealFpuDZmx23EPRF.v", fresco_blend=True)
    assert "FpuD" in soc.cpu_core and "Zmx23" in soc.cpu_core and soc.cpu_core.endswith("EPRF.v")
    assert soc.audio_pipe and soc.chisel_tri_pre and soc.chisel_poly and soc.fresco_overlap == 3
    assert soc.vivado_directives == "perf" and soc.sys_mhz == 1000 / 9


def test_the_netlists_live_in_build_vexgen() -> None:
    soc = board_soc.KESTREL_V13
    assert soc.cpu_netlist == board_soc.FPGA / "build/vexgen/VexRiscv_I16w2D16w2SealFpuZmxE.v"
    assert soc.parser_defaults()["sound_core"] == str(board_soc.FPGA / "build/vexgen/VexRiscv_SndNdD16Dyn8Sx.v")


@pytest.mark.parametrize(
    ("field", "value", "match"),
    [("ziggy_reads", "turbo", "ziggy_reads 'turbo'"), ("vivado_directives", "magic", "vivado_directives"),
     ("posted", -1, "posted -1"), ("sys_mhz", 0.0, "sys 0.0 MHz"), ("fresco_overlap", 4, "fresco_overlap 4")],
)  # fmt: skip
def test_an_impossible_parameter_is_refused_at_definition(field: str, value: object, match: str) -> None:
    with pytest.raises(BoardSocError, match=match):
        dataclasses.replace(board_soc.KESTREL_V13, **{field: value})  # type: ignore[arg-type]  # the bad value is the test


def test_make_names_the_same_netlists_as_the_table() -> None:
    """board.mk keeps the two netlists as make prerequisites of `make bitstream`."""
    for b in boards.BOARDS.values():
        mk = (boards.FPGA / "boards" / b.directory / "board.mk").read_text()
        assert f"BOARD_CPU_CORE := build/vexgen/{b.soc.cpu_core}\n" in mk, b.name
        assert f"BOARD_SOUND_CORE := build/vexgen/{b.soc.sound_core}\n" in mk, b.name
        assert "BOARD_SOC_FLAGS" not in mk, b.name


def test_soc_params_has_a_default_for_everything_but_the_two_cores() -> None:
    soc = SocParams("a.v", "b.v")
    assert (soc.blit, soc.posted, soc.read_bypass, soc.ziggy_reads) == (True, 8, False, "prefetch")


def test_ziggy_core_defaults_name_kestrels_own_netlist() -> None:
    assert board_soc.ziggy_core() == "VexRiscv_I16w2D16w2SealFpuZmxE.v" == board_soc.KESTREL_V13.cpu_core


def test_ziggy_core_names_peregrines_d_cache_and_zmx2_cores() -> None:
    assert board_soc.ziggy_core(32, 4, zmx2=True) == "VexRiscv_I16w2D32w4SealFpuZmx2E.v"
    assert board_soc.ziggy_core(64, 4) == "VexRiscv_I16w2D64w4SealFpuZmxE.v"
    assert board_soc.ziggy_core(32, 4, zmx3=True) == "VexRiscv_I16w2D32w4SealFpuZmx23E.v"


def test_zmx3_is_peregrines_all_sys111_with_the_v3_core_only() -> None:
    a, b = board_soc.PEREGRINE_ALL_SYS111, board_soc.PEREGRINE_ALL_ZMX3_SYS111
    assert b.cpu_core == "VexRiscv_I16w2D32w4SealFpuZmx23E.v" and a.cpu_core != b.cpu_core
    assert dataclasses.replace(a, cpu_core=b.cpu_core) == b
    with pytest.raises(board_soc.BoardSocError):
        board_soc.ziggy_core(16, 2, zmx3=True)


@pytest.mark.parametrize(("kib", "ways"), [(8, 2), (16, 4), (64, 2), (32, 1)])
def test_ziggy_core_refuses_a_geometry_with_no_netlist(kib: int, ways: int) -> None:
    with pytest.raises(BoardSocError, match="no netlist"):
        board_soc.ziggy_core(kib, ways)


def test_peregrines_ziggy_candidate_moves_only_the_cart_core() -> None:
    z = board_soc.PEREGRINE_ZIGGY
    assert z == dataclasses.replace(board_soc.KESTREL_V13_ASTRO, cpu_core="VexRiscv_I16w2D32w4SealFpuZmx2E.v")
    assert board_soc.PEREGRINE_ZIGGY_SYS111 == dataclasses.replace(z, sys_mhz=board_soc.PEREGRINE_SYS111.sys_mhz)
