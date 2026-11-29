"""The board SoC's simulation (soc/hp_sim.py, cycles/board.mk): run carts on the
cart CPU with main RAM and the video DMA in a model of the PS's DDR behind HP0
and HP1, and compare the PFB hashes with apps/harness/scene_hash.mjs and the native host
(the verdict is tools/video_sim_report.py's: ran to the end, no underrun, both
references equal). The DDR holds the cart's shelf disk as the glass places it
(tools/ddr_init.py), and both references mount the same disk (--disk).

    uv run python tools/hp_sim_run.py tutorial                 # 10 frames, hashed every 5
    uv run python tools/hp_sim_run.py tutorial --frames 4 --every 2
    uv run python tools/hp_sim_run.py polkadots_f32 --fpu       # hard-float images on the FPU core (make soc-hp-fpu)
    uv run python tools/hp_sim_run.py polkadots --fpud          # PEREGRINE's RV32D images (ZM_FPU=2) on its D core
                                                                # (make soc-hp-fpud)
    uv run python tools/hp_sim_run.py gem --no-build --run-id wt1   # images built beforehand (under build.lock);
                                                                     # /dev/shm/zm_hp_gem_wt1, not another checkout's
    uv run python tools/hp_sim_run.py gem --data-disk st_replay --pointer 5:40:30:0,10:40:30:1,...
                                    # GEM over ST Replay's data disk, the mouse scripted (tools/hp_sim_variant.py)
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path

FPGA = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(FPGA))
# After the path insert: tools/ is not a package.
import cycles_run
import video_sim_report
from hp_sim_variant import Variant, parse_pointer

HCYC = FPGA / "build/hcycles"
SOC = FPGA / "build/soc_hp"


def run_one(tag: str, timeout: int, fpu: str = "", run_id: str = "", var: Variant | None = None) -> str:
    """fpu: the images' suffix and their model's, "" (soft), "_fpu" (ZM_FPU=1) or "_fpud" (ZM_FPU=2)."""
    var = var or Variant()
    rundir = Path("/dev/shm") / f"zm_hp_{tag}{fpu}{run_id and '_' + run_id}"
    env = dict(os.environ, ZM_SOC=f"{SOC}{fpu}", ZM_INIT="sim_zm_ddr.init")
    image = HCYC / f"sim{fpu}" / tag / f"zm_ddr{var.suffix}.init"
    cmd = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=6G", "-p", "MemorySwapMax=0"]
    cmd += [str(FPGA / "tools/cycles_sim.sh"), str(image), str(rundir), str(timeout)]
    rc = subprocess.run(cmd, env=env, check=False).returncode
    dst = HCYC / "uart" / f"{tag}{fpu}{var.suffix}.txt"
    dst.parent.mkdir(parents=True, exist_ok=True)
    uart = rundir / "uart.txt"
    dst.write_bytes(uart.read_bytes() if uart.exists() else b"")
    subprocess.run(["rm", "-rf", str(rundir)], check=False)
    verdict = video_sim_report.verdict(tag, video_sim_report.parse(dst.read_text()), disk=True, suffix=var.suffix)
    return f"hp {tag:16} rc={rc} {verdict}  ({dst.relative_to(FPGA)})"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("carts", nargs="+")
    ap.add_argument("--frames", type=int, default=10)
    ap.add_argument("--every", type=int, default=5)
    ap.add_argument("--timeout", type=int, default=4 * 3600)
    ap.add_argument("--fpu", action="store_true", help="ZM_FPU=1 images on build/soc_hp_fpu (the f32 FPU core)")
    ap.add_argument("--fpud", action="store_true", help="ZM_FPU=2 images on build/soc_hp_fpud (PEREGRINE's RV32D core)")
    ap.add_argument("--run-id", default="", help="suffix of the /dev/shm run directory (two checkouts, one cart)")
    # The images and references under the build lock, the long sim under a sim slot:
    # --build-only under prototypes/_gate_logs/build.lock, then --no-build under a sim lock.
    ap.add_argument("--build-only", action="store_true", help="build the images and the references, run nothing")
    ap.add_argument("--no-build", action="store_true", help="run what --build-only built")
    ap.add_argument("--data-disk", help="mount site/carts/demo-<TAG>.zmd as a data disk (GEM), not the cart's own")
    ap.add_argument("--pointer", default="", help="the mouse: F:x:y:buttons,... (ZM_SIM_POINTER / --call pointer)")
    a = ap.parse_args()
    var = Variant(a.data_disk, parse_pointer(a.pointer))
    fpu, zm_fpu = ("_fpud", ["ZM_FPU=2"]) if a.fpud else ("_fpu", ["ZM_FPU=1"]) if a.fpu else ("", [])
    sim = f"sim{fpu}"
    images = [f"build/hcycles/{sim}/{t}/zm_ddr.init" for t in a.carts]
    if not a.no_build:
        cycles_run.make("memmap", *[f"build/host/{t}/host" for t in a.carts], frames=a.frames, every=a.every, jobs=1)
        cycles_run.make(*images, *zm_fpu, *var.make_vars(), frames=a.frames,
                        every=a.every, jobs=1)  # fmt: skip
        for tag in a.carts:
            if var.suffix:
                zmd = cycles_run.shelf_disk(tag)
                var.image(tag, zmd)
                var.references(tag, a.frames, a.every, ["--disk", str(zmd)] if zmd else [])
            else:
                cycles_run.references(tag, a.frames, a.every, disk=True)
    if a.build_only:
        return 0
    bad = 0
    for tag in a.carts:
        line = run_one(tag, a.timeout, fpu, a.run_id, var)
        print(line, flush=True)
        bad += not line.split("  (")[0].endswith(" ok")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
