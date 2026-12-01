"""The ZigMachine SoC: a VexRiscv cart CPU, its RAM, and the machine's blocks as
they are written. Two targets share one SoC class:

    uv run python soc/zigmachine_soc.py --target sim          # generate (and --run with Verilator)
    uv run python soc/zigmachine_soc.py --target z7 --build   # bitstream (needs the board XDC)

Without --run, `sim` elaborates the SoC and writes its CSR map and C headers
(build/soc_sim/csr.json, software/include/generated/) but no gateware, so it
works with no simulator installed: it is what `make soc` checks. --run needs
Verilator.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path

from litex.build.generic_platform import Pins, Subsignal
from litex.build.sim import SimPlatform
from litex.build.sim.config import SimConfig
from litex.soc.integration.builder import Builder
from litex.soc.integration.soc import SoCRegion
from litex.soc.integration.soc_core import SoCCore
from litex.soc.interconnect import axi
from migen import Cat, ClockDomain, If, Module, Signal

from soc import boards
from soc.zm_audio_soc import add_audio, hdmi_out
from soc.zm_audio_vol import ZMAudioVolume
from soc.zm_glass import ZMGlass, ps7_gp0
from soc.zm_video import ZMVideoTiming
from soc.zm_video_pipe import TUBE_BOARD, WINDOW_BYTES, ZMVideo
from soc.zm_video_snoop import ZMVideoSnoop, attach_snoop, drained

FPGA = Path(__file__).resolve().parent.parent
SYS_CLK_SIM = int(1e6)
PIX_CLK = int(40e6)  # VESA 800x600 @ 60 Hz, see rtl/video/zm_vtiming.v
VIDEO_WINDOW = (
    0x90000000  # in the uncached IO region: the video registers, palettes and BEAM table (soc/zm_video_pipe.py)
)
SIM_IO = [
    ("sys_clk", 0, Pins(1)),
    ("sys_rst", 0, Pins(1)),
    (
        "serial",
        0,
        Subsignal("source_valid", Pins(1)),
        Subsignal("source_ready", Pins(1)),
        Subsignal("source_data", Pins(8)),
        Subsignal("sink_valid", Pins(1)),
        Subsignal("sink_ready", Pins(1)),
        Subsignal("sink_data", Pins(8)),
    ),
]


class _SimCRG(Module):
    """sys from the sim's clocker, with a power-on reset. Without the reset
    pulse VexRiscv never loads its reset vector and fetches from 0 forever."""

    def __init__(self, clk: object) -> None:
        self.clock_domains.cd_sys = ClockDomain()
        self.clock_domains.cd_por = ClockDomain(reset_less=True)
        por = Signal(4, reset=15)
        self.comb += [self.cd_sys.clk.eq(clk), self.cd_por.clk.eq(clk), self.cd_sys.rst.eq(por != 0)]
        self.sync.por += If(por != 0, por.eq(por - 1))


class ZigMachineSoC(SoCCore):
    # TIMING: LiteX registers the Wishbone->CSR bridge only when the SoC has SDRAM. Without it the
    # arbiter grant -> decoder -> bridge -> CSR bank `re` cone was the z7's critical path (11 LUTs).
    csr_bridge_register = False

    def add_csr_bridge(self, name: str = "csr", origin: int | None = None, register: bool = False) -> None:
        super().add_csr_bridge(name=name, origin=origin, register=register or self.csr_bridge_register)

    def __init__(
        self,
        platform: object,
        sys_clk: int,
        video_cd: str,
        rom_size: int = 0x8000,
        main_ram_size: int = 0x10000,
        glass: bool = False,
        video_hp: axi.AXIInterface | None = None,
        hdmi: bool = True,
        audio: dict[str, object] | None = None,
        hp_probe: bool = False,
        fresco_overlap: int = 0,
        fresco_blend: bool = False,
        **kwargs: object,
    ) -> None:
        if glass:  # the board's SoC and soc/hp_sim.py: the firmware times itself with ZMCycles and
            # never reads timer0 or the identifier string, so neither is built (LUTs). Nor is the 8 KiB
            # SRAM at 0x1000_0000: everything links in DDR, and with no ROM LiteX builds no BIOS to need it.
            # Nor LiteX's `ctrl` block (soft reset, scratch, the bus-error counter): nothing in
            # fpga/cycles or the glass reads it (2026-11-01; the firmware's csr_addr.h comes from the
            # sim's csr.json, so both maps move together, tools/cycles_csr.py --hp-check).
            kwargs.setdefault("with_timer", False)
            kwargs.setdefault("with_ctrl", False)
            # The UART's FIFOs: the board's is a stub nothing drains (LUTRAM and pointers for nothing),
            # the sim's console drains a byte a clock; 2 deep keeps the CSRs and the behaviour.
            kwargs.setdefault("uart_fifo_depth", 2)
            kwargs.setdefault("integrated_sram_size", 0)
        SoCCore.__init__(
            self,
            platform,
            clk_freq=sys_clk,
            ident="" if glass else "ZigMachine",
            cpu_type="vexriscv",
            cpu_variant="standard",
            integrated_rom_size=rom_size,
            integrated_main_ram_size=main_ram_size,
            **kwargs,
        )
        if video_cd == "pipe":  # the board: the whole pipeline, out through HDMI (not in soc/hp_sim.py)
            self._add_video_pipe(platform, glass, video_hp, hdmi, audio, hp_probe, fresco_overlap, fresco_blend)
        else:
            self.video = ZMVideoTiming(platform, cd=video_cd)
        self.irq.add("video", use_loc_if_exists=True)

    def _add_video_pipe(
        self,
        platform: object,
        glass: bool,
        hp: axi.AXIInterface | None,
        hdmi: bool,
        audio: dict[str, object] | None,
        hp_probe: bool = False,
        overlap: int = 0,
        blend: bool = False,
    ) -> None:
        """hp: the video DMA's AXI3 HP port (soc/zm_board_mem.py), else a Wishbone master on the bus.
        audio: soc/zm_audio_soc.py add_audio's arguments (its HP port `hp`, `tap`, `break_`); the
        picture then leaves through zm_hdmi_out with the sound, not zm_dvi_out.
        hp_probe: the read path's debug probe (soc/zm_hp_probe.py), for board-debug builds only.
        overlap: FRESCO's overlapped pass (soc/zm_video_pipe.py ZMVideo), PEREGRINE only.
        blend: FRESCO's blend modes + true-colour key (ZMVideo, HW 1.22.0), PEREGRINE only."""
        pads = None
        if hdmi:
            req = platform.request  # type: ignore[attr-defined]  # untyped LiteX platform
            lanes = ["D0", "D1", "D2", "CLK"]  # zm_dvi_out's {clock, red, green, blue}, low bit first
            pads = {s.lower(): Cat(*[req(f"HDMI1_{lane}_{s}") for lane in lanes]) for s in ("P", "N")}
        overlay = None
        if glass:  # the ARM's front panel (docs/hardware/FPGA_GLASS.md): GP0 registers, the OSD, the cart CPU's reset
            self.glass = ZMGlass(platform)
            if hp is None:  # with HP ports, soc/zm_board_mem.py makes the one PS7 (GP0 + HP0 + HP1)
                self.specials += ps7_gp0(self.glass.axi)
            self.comb += self.cpu.reset.eq(~self.glass.cpu_run)
            overlay = self.glass.overlay if hdmi else None  # the OSD only exists on the wire
        run = self.glass.cpu_run if glass else None  # the HP DMA runs only while CTRL.RUN (soc/zm_video_axi.py)
        # TUBE_BOARD: black. The old #121010 tube behind a transparent pixel showed dark grey on the
        # TV, against black borders (ancool, Matt 2026-10-20); the browser's is black too now.
        self.video = ZMVideo(
            platform, None if audio else pads, overlay=overlay, hp=hp, hp_enable=run, probe=hp_probe, tube=TUBE_BOARD,
            overlap=overlap, blend=blend,
        )
        if audio is not None:  # the machine's sound (soc/zm_audio_soc.py), and HDMI with it
            add_audio(self, platform, **audio)  # type: ignore[arg-type]  # values typed by add_audio's own signature
            if pads is not None:  # the OSD's volume and mute (REG_AUDIO_VOL), when there is a glass
                src = ZMAudioVolume(self.zm_audio, self.glass.audio_vol) if glass else self.zm_audio
                if glass:
                    self.zm_audio_vol = src
                self.specials += hdmi_out(src, platform, self.video.pic, pads)
        region = SoCRegion(origin=VIDEO_WINDOW, size=WINDOW_BYTES, cached=False)
        self.bus.add_slave("zm_video", self.video.bus, region)
        if hp is None:
            self.bus.add_master(name="zm_video_dma", master=self.video.dma)
        # VIDEO SNOOP (rtl/video/README.md "The video region"): the cart's stores to its region, tapped
        # off the CPU's data bus, delivered every cycle. A store the snoop has seen is in DDR once the HP
        # bridge (soc/zm_hp.py) has no store left to post: `stores_idle`, driven by add_cpu_memory, is
        # always high for the blocking bridge (a store is acked on its write response) and low while a
        # posted one (soc/zm_hp_posted.py) is not yet in DDR. `drained` waits for both.
        self.stores_idle = Signal(reset=1)
        self.video_snoop = ZMVideoSnoop(self.cpu.dbus, None, self.video.vbase.storage, Signal(16, reset=1))
        self.comb += [
            *attach_snoop(self.video, self.video_snoop),
            self.video.drained.eq(drained(self.video_snoop, self.stores_idle)),
        ]


def build_sim(args: argparse.Namespace) -> None:
    platform = SimPlatform("SIM", SIM_IO)
    soc = ZigMachineSoC(platform, SYS_CLK_SIM, "sys", uart_name="sim")
    soc.crg = _SimCRG(platform.request("sys_clk"))
    sim_config = SimConfig()
    sim_config.add_clocker("sys_clk", freq_hz=SYS_CLK_SIM)
    sim_config.add_module("serial2console", "serial")
    builder = Builder(soc, output_dir=str(FPGA / "build/soc_sim"), compile_software=args.run)
    builder.build(sim_config=sim_config, run=args.run, build=args.run)


def build_z7(args: argparse.Namespace) -> None:
    from soc import zm_z7  # the board's clocks and core: soc/zm_z7.py (it imports this module)

    zm_z7.build_z7(args)


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--target", choices=["sim", "z7"], required=True)
    p.add_argument("--run", action="store_true", help="sim: compile and run with Verilator")
    p.add_argument("--build", action="store_true", help="z7: run the toolchain to a bitstream")
    p.add_argument(
        "--board", choices=sorted(boards.BOARDS), default=boards.current().name,
        help="z7: the board (soc/boards.py; default $ZM_BOARD, else kestrel): its part, XDC and build/<board>/",
    )  # fmt: skip
    p.add_argument("--toolchain", choices=["vivado", "openxc7"], default="openxc7")
    p.add_argument("--osc", default="PL_CLK_50M", help="z7: the XDC port of the PL oscillator (Z7-Lite: 50 MHz on N18)")
    p.add_argument("--osc-hz", type=int, default=int(50e6), help="z7: its frequency (check the schematic)")
    p.add_argument("--no-glass", action="store_true", help="z7: no ARM front panel; the CPU runs from reset (JTAG)")
    p.add_argument("--blit", action="store_true", help="z7: the blitter on HP2 (soc/zm_blit_soc.py; needs the glass)")
    p.add_argument("--no-audio", action="store_true", help="z7: no sound core (HP3) and DVI, not HDMI with audio")
    p.add_argument(
        "--sound-cpu", action="store_true",
        help="z7: the players on the sound CPU (soc/zm_sound_cpu.py), sharing HP3 with the core's PCM",
    )  # fmt: skip
    p.add_argument(
        "--sound-core", help="z7: BARD's vexgen netlist (default soc/zm_sound_cpu.py SOUND_CORE: SndNdD16, D$ 16 KB since v1.1), e.g. build/vexgen/VexRiscv_SndNd.v for the old 4 KB"
    )
    p.add_argument(
        "--posted", type=int, default=8, help="z7: ZIGGY's HP0 store buffer (soc/zm_hp_posted.py), 0 = blocking"
    )
    p.add_argument(
        "--no-read-bypass", action="store_true", help="z7: every ZIGGY read waits for the drain (soc/zm_hp_bypass.py)"
    )
    p.add_argument(
        "--ziggy-reads", choices=("base", "fast", "prefetch"), default="prefetch",
        help="z7: ZIGGY's refill path (soc/zm_board_mem.py READ_MODES; docs/hardware/studies/ZIGGY_BIG_READS_STUDY.md)",
    )  # fmt: skip
    p.add_argument("--sys-mhz", type=float, default=100.0, help="z7: the sys clock (CPU, bus)")
    p.add_argument("--comp-mhz", type=float, default=125.0, help="z7: the compositor's clock (soc/zm_video_cdc.py)")
    p.add_argument(
        "--cpu-netlist", help="z7: a vexgen VexRiscv netlist (default soc/zm_z7.py BOARD_CORE), or `standard`"
    )
    p.add_argument("--out", help="z7: the build directory (default fpga/build/<board>/soc_z7)")
    p.add_argument("--astro", action="store_true", help="z7: ASTROLABE's mailbox (soc/zm_astro.py, SPIKE)")
    p.add_argument(
        "--fresco-overlap", type=int, choices=(0, 1, 2, 3), default=0,
        help="z7: FRESCO's overlapped pass (rtl/video/zm_video_comp.v OVERLAP; PEREGRINE, R85), 0 = KESTREL's",
    )  # fmt: skip
    p.add_argument(
        "--fresco-blend", action="store_true",
        help="z7: FRESCO's blend modes + true-colour key (rtl/video/zm_video_comp.v BLEND, HW 1.22.0; PEREGRINE, R1)",
    )  # fmt: skip
    p.add_argument("--chisel-poly", action="store_true", help="z7: CHISEL's POLY op (zm_blit POLY = 1, HW 1.21.0; needs --blit)")
    p.add_argument("--vu1", action="store_true", help="z7: VU1, the geometry core on HP2 beside CHISEL (soc/zm_vu.py; needs --blit)")
    p.add_argument("--chisel-tri-pre", action="store_true", help="z7: CHISEL's TRIANGLE step registered (zm_blit TRI_PRE = 1; PEREGRINE at 111.1 MHz)")
    p.add_argument("--audio-pipe", action="store_true", help="z7: CHORUS's PCM product and mix sums registered (PIPE = 1; PEREGRINE at 111.1 MHz)")
    p.add_argument("--hp-probe", action="store_true", help="z7: the read path's debug probe (cycles/bdiag.c mode 4)")
    p.add_argument("--vivado-explore", action="store_true", help="z7, vivado: --vivado-directives explore")
    p.add_argument(
        "--vivado-directives", choices=("default", "explore", "closure", "fit", "fit_timing", "fit_netdelay", "perf"), default="default",
        help="z7, vivado: directive set (soc/zm_z7.py DIRECTIVES; closure = c72c58ca's, fit = area synthesis)",
    )  # fmt: skip
    p.add_argument("--vivado-threads", type=int, default=2, help="z7, vivado: general.maxThreads (memory)")
    p.add_argument(
        "--release", action="store_true",
        help="z7: the board's release SoC (soc/boards.py Board.soc, `make bitstream`) as the defaults; a flag still wins",
    )  # fmt: skip
    return p


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    """The command line; with --release, the board's SoC parameters (soc/boards.py) are the defaults."""
    p = parser()
    args = p.parse_args(argv)
    if args.release:  # parse again with the board's parameters as defaults: given flags keep their values
        p.set_defaults(**boards.get(args.board).soc.parser_defaults())
        args = p.parse_args(argv)
    return args


def main() -> None:
    args = parse_args()
    os.environ["ZM_BOARD"] = args.board  # soc/platform_z7.py and soc/openxc7.py read it
    (build_sim if args.target == "sim" else build_z7)(args)


if __name__ == "__main__":
    main()
