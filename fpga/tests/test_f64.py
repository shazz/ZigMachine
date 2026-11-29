"""RV32D on PEREGRINE's cart core (vexgen `double`: FpuPlugin withDouble, a 64-bit D$ behind ZmDBus64).

tests/f64/f64.c runs ~34,000 vectors on the core in Verilator (tests/tb/dcache_tb.cpp): every D op in the
four rounding modes the host can set (RMM has no x86 twin), each result's bits and fflags against
tests/f64/f64_ref.c, what RISC-V requires computed on the host. VexRiscv's two known deviations (the FMA is
not fused; sign injection keeps a NaN's sign) are counted, not failed (f64.c says why that is safe). The
three-way hash: the wasm-reachable vectors as plain C, soft-float (libgcc) and on the FPU, equal to the host's.
tests/f64/bus.c: the 64-bit D$'s bus is the 32-bit D$'s, beat for beat (refills, IO words, stores).
tests/f64/mix.c: ops in flight together (FpuCore's merge with two results a clock) against one at a time.
tests/f64/single.c: fdiv.s / fsqrt.s on the D core's wide units against the f32 core, results and fflags.
ZM_RTL_BREAK=1: a core without D, a reference broken one rule at a time, and a mutant bridge must be caught.

Needs Verilator, riscv64-unknown-elf-gcc, a host cc and build/vexgen/VexRiscv_*FpuD*.v
(make -C fpga vexgen-peregrine-f64); each part skips without them.
"""

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

FPGA = Path(__file__).resolve().parent.parent
SRC = FPGA / "tests" / "f64"
BUILD = FPGA / "build" / "tests" / "f64"
VEXGEN = FPGA / "build" / "vexgen"
TB = FPGA / "tests/tb/dcache_tb.cpp"
D_CORES = sorted(p.stem.removeprefix("VexRiscv_") for p in VEXGEN.glob("VexRiscv_*FpuD*.v"))
PLAIN = "I16w2D32w4SealFpuZmx2E"  # improvement 3's core: the f32 FPU, no D
MUTANTS = ["wide_one_beat", "halves_swapped", "io_both_words"]  # ZmDBus64's break_ names
FPU_MUTANTS = ["add_exp12", "mul_exp1", "back_carry", "merge_grant", "single_early", "div_pre", "add_zero"]  # FpuParameter.zmBrk (vexgen/patches/fpucore_timing111.patch)
# sign injections of a NaN rs1 whose b would change its sign (f64_gen.c's 3 NaN edges): FpuCore keeps it
SGNJ_NAN_SIGN_KEPT = 96
TOOLS = [t for t in ("verilator", "riscv64-unknown-elf-gcc", "cc") if shutil.which(t) is None]
D_ARCH = ["-march=rv32imfd_zicsr", "-mabi=ilp32f"]  # PEREGRINE's image ABI (docs/project/DECISIONS.md 2026-11-28)


def _tb(name: str) -> Path:
    netlist = VEXGEN / f"VexRiscv_{name}.v"
    if TOOLS or not netlist.exists():
        pytest.skip(f"needs {', '.join(TOOLS) or netlist}")
    obj = BUILD / f"obj_{name}"
    exe = obj / "dcache_tb"
    if exe.exists() and exe.stat().st_mtime > max(netlist.stat().st_mtime, TB.stat().st_mtime):
        return exe
    obj.mkdir(parents=True, exist_ok=True)
    cmd = ["verilator", "--cc", "--exe", "--build", "-j", "4", "-O2", "-Wno-fatal", "-Wno-lint", "-Wno-style"]
    cmd += ["--top-module", "VexRiscv", f"-I{FPGA / 'rtl/seal'}", "--Mdir", str(obj), "-o", "dcache_tb"]
    cmd += [str(netlist), str(FPGA / "rtl/seal/zm_seal.v"), str(TB)]
    subprocess.run(cmd, check=True, capture_output=True)
    return exe


def _table(brk: int = 0) -> Path:
    """The vectors, from the host reference (ZM_F64_BREAK=brk breaks one of its rules)."""
    out = BUILD / f"ref{brk}"
    out.mkdir(parents=True, exist_ok=True)
    gen = out / "f64_gen"
    cmd = ["cc", "-O0", "-frounding-math", "-fsignaling-nans", "-std=c11", f"-DZM_F64_BREAK={brk}"]
    subprocess.run([*cmd, "-o", str(gen), str(SRC / "f64_gen.c"), str(SRC / "f64_ref.c"), "-lm"], check=True)
    subprocess.run([str(gen), str(out / "f64_tab.h")], check=True)
    return out


def _elf(name: str, src: str, inc: Path, arch: list[str], defs: tuple[str, ...] = (), start: str = "tests/zmx/start.S") -> Path:
    elf = BUILD / f"{name}.elf"
    cmd = ["riscv64-unknown-elf-gcc", *arch, "-O2", "-nostdlib", "-ffreestanding", "-ffp-contract=off", *defs]
    cmd += [f"-I{SRC}", f"-I{inc}", "-T", str(SRC / "link.ld"), str(FPGA / start), str(SRC / src)]
    cmd += [str(FPGA / "cycles/zm_mathd.c")] if src == "f64.c" else []  # the system's f64 rounding (empty without D)
    subprocess.run([*cmd, "-lgcc", "-Wl,--no-warn-rwx-segments", "-o", str(elf)], check=True, capture_output=True)
    return elf


def _run(tb: Path, elf: Path, irq: int = 0) -> tuple[int, list[int], str]:
    env = {**os.environ, "ZM_TB_CYCLES": "200000000", "ZM_TB_IRQ": str(irq)}
    r = subprocess.run([str(tb), str(elf)], capture_output=True, text=True, timeout=900, check=False, env=env)
    return r.returncode, [int(v) for v in re.findall(r"^REPORT (\d+)$", r.stdout, re.MULTILINE)], r.stdout


def _hash(table: Path) -> int:
    return int(re.search(r"#define HASH3 (\d+)u", (table / "f64_tab.h").read_text()).group(1))


@pytest.mark.parametrize("core", D_CORES or ["(no FpuD netlist)"])
def test_every_d_op_matches_the_reference(core: str) -> None:
    table = _table()
    code, rep, out = _run(_tb(core), _elf("f64_d", "f64.c", table, D_ARCH))
    n, bad, dev_fma, dev_sgnj, h, _, traps = rep[0], *rep[-6:]
    assert code == 0 and bad == 0, f"{bad} of {n} vectors wrong, first rows {rep[1:-6][:40]}\n{out[-2000:]}"
    assert n > 30000 and traps == 0 and h == _hash(table)
    assert dev_fma < 1000 and dev_sgnj == SGNJ_NAN_SIGN_KEPT, (dev_fma, dev_sgnj)


@pytest.mark.parametrize("core", D_CORES or ["(no FpuD netlist)"])
def test_soft_float_hashes_as_the_fpu_and_the_host(core: str) -> None:
    table = _table()
    code, rep, out = _run(_tb(core), _elf("f64_soft", "f64.c", table, ["-march=rv32im_zicsr", "-mabi=ilp32"], ("-DF64_SOFT",)))
    assert code == 0 and rep[-3] == _hash(table), out
    _, rep_d, _ = _run(_tb(core), _elf("f64_d", "f64.c", table, D_ARCH))
    assert rep_d[-2] == rep[-2], f"the dependent chain: FPU {rep_d[-2]}, soft-float {rep[-2]}"


@pytest.mark.parametrize("core", D_CORES or ["(no FpuD netlist)"])
def test_the_d_bus_is_the_32_bit_bus(core: str) -> None:
    code, rep, out = _run(_tb(core), _elf("bus_d", "bus.c", BUILD, D_ARCH, ("-DBUS_D",)))
    assert code == 0, f"{code} checks failed: {rep}\n{out}"
    plain, rep_plain, _ = _run(_tb(PLAIN), _elf("bus", "bus.c", BUILD, ["-march=rv32imf_zicsr", "-mabi=ilp32f"]))
    assert plain == 0 and rep_plain == rep[: len(rep_plain)], (rep_plain, rep)  # the f32 core's shape, value for value


@pytest.mark.parametrize("core", D_CORES or ["(no FpuD netlist)"])
def test_interrupts_with_fp_commands_in_flight_change_nothing(core: str) -> None:
    """A timer interrupt every 97 cycles lands on every kind of FP instruction (and on one waiting in
    the command register of a `fpupipe` core): every vector and the dependent chain must be unchanged."""
    table = _table()
    elf = _elf("f64_irq", "f64.c", table, D_ARCH, ("-DF64_IRQ",), start="tests/f64/irq_start.S")
    code, rep, out = _run(_tb(core), elf, irq=97)
    _, soft, _ = _run(_tb(core), _elf("f64_soft", "f64.c", table, ["-march=rv32im_zicsr", "-mabi=ilp32"], ("-DF64_SOFT",)))
    bad, chain, traps, irqs = rep[-7], rep[-3], rep[-2], rep[-1]
    assert code == 0 and bad == 0 and traps == 0, f"{bad} vectors wrong under interrupts\n{out[-1500:]}"
    assert chain == soft[-2] and irqs > 10000, (chain, soft[-2], irqs)


@pytest.mark.parametrize("core", D_CORES or ["(no FpuD netlist)"])
def test_ops_in_flight_together_give_what_they_give_one_at_a_time(core: str) -> None:
    """tests/f64/mix.c: a divide or a square root with adds and multiplies (single and double) behind it, at
    every alignment of their results in FpuCore's merge; the vectors above never have two results a clock."""
    code, rep, out = _run(_tb(core), _elf("mix_d", "mix.c", BUILD, D_ARCH))
    assert code == 0 and rep == [480, 0], f"{rep}\n{out[-500:]}"


@pytest.mark.parametrize("core", D_CORES or ["(no FpuD netlist)"])
def test_single_precision_divides_and_roots_are_the_f32_cores(core: str) -> None:
    """tests/f64/single.c: 20,120 fdiv.s / fsqrt.s pairs in five rounding modes, results and fflags hashed; the D
    core's 53-bit units (stopped early for a single with vexgen `singlefast`) must give the f32 core's hash."""
    elf = _elf("single", "single.c", BUILD, ["-march=rv32imf_zicsr", "-mabi=ilp32f"])
    code, rep, out = _run(_tb(core), elf)
    plain, rep_plain, _ = _run(_tb(PLAIN), elf)
    assert code == 0 and plain == 0 and rep[0] == 20120 and rep == rep_plain, f"{rep} vs the f32 core's {rep_plain}\n{out[-300:]}"


_BREAK = pytest.mark.skipif(os.environ.get("ZM_RTL_BREAK") != "1", reason="set ZM_RTL_BREAK=1 to run the break tests")


@_BREAK
def test_a_core_without_d_fails() -> None:
    code, rep, out = _run(_tb(PLAIN), _elf("f64_d", "f64.c", _table(), D_ARCH))
    assert code == 1 and rep[-1] > 0, f"a core without D passed: the test proves nothing\n{out[-1000:]}"


@_BREAK
@pytest.mark.parametrize("brk", [1, 2, 3], ids=["min_signed_zero", "rup_as_rne", "cvt_nan_indefinite"])
def test_a_broken_reference_is_caught(brk: int) -> None:
    if not D_CORES:
        pytest.skip("needs a FpuD netlist")
    code, rep, _ = _run(_tb(D_CORES[0]), _elf(f"f64_brk{brk}", "f64.c", _table(brk), D_ARCH))
    assert code == 1 and rep[-6] > 0, f"reference break {brk} went unnoticed"


@_BREAK
@pytest.mark.parametrize("mut", MUTANTS)
def test_a_broken_bridge_is_caught(mut: str) -> None:
    name = f"F64Brk_{mut}"  # no "Zmx2" or "FpuD" in the name: test_zmx2's and this file's globs skip it
    if not (VEXGEN / f"VexRiscv_{name}.v").exists():
        spec = f"{name}:16384:2:32768:4:seal,double,zmxearly,zmx2,brk={mut}"
        subprocess.run([str(FPGA / "vexgen/gen.sh"), spec], check=True, capture_output=True)
    code, rep, out = _run(_tb(name), _elf("bus_d", "bus.c", BUILD, D_ARCH, ("-DBUS_D",)))
    code2, rep2, _ = _run(_tb(name), _elf("f64_d", "f64.c", _table(), D_ARCH))
    assert code != 0 or code2 != 0, f"bridge mutant {mut} went unnoticed: bus {rep}, f64 {rep2[-6:]}"


@_BREAK
@pytest.mark.parametrize("mut", FPU_MUTANTS)
def test_a_broken_fpu_timing_stage_is_caught(mut: str) -> None:
    """addpipe, mulpipe and backpipe each registered a value a stage early: the wrong value there must fail vectors."""
    name = f"F64Brk_{mut}"
    if not (VEXGEN / f"VexRiscv_{name}.v").exists():
        spec = f"{name}:16384:2:32768:4:seal,double,zmxearly,zmx2,fpupipe,roundpipe,addpipe,mulpipe,backpipe,mergepipe,singlefast,divdirect,brk={mut}"
        subprocess.run([str(FPGA / "vexgen/gen.sh"), spec], check=True, capture_output=True)
    code, rep, _ = _run(_tb(name), _elf("f64_d", "f64.c", _table(), D_ARCH))
    mix, mixed, _ = _run(_tb(name), _elf("mix_d", "mix.c", BUILD, D_ARCH))  # merge_grant: only with two results a clock
    elf = _elf("single", "single.c", BUILD, ["-march=rv32imf_zicsr", "-mabi=ilp32f"])  # single_early: fdiv.s / fsqrt.s
    single = _run(_tb(name), elf)[1] != _run(_tb(PLAIN), elf)[1]
    caught = (code == 1 and rep[-6] > 0) or (mix != 0 and mixed[1] > 0) or single
    assert caught, f"FPU mutant {mut} went unnoticed: {rep[-6:]}, {mixed}"
