"""Generate the per-cart half of the native host (fpga/host/): the env imports,
the --call export table and the RAM high-water constants, as one C file.

    uv run python tools/host_gen.py --build build/host/<tag> --cart ../site/carts/demo-<tag>.wasm

It reads the wasm2c headers (machine.h and rom.h in build/host/common, cart.h in
--build) rather than a hand-written list, so every cart gets exactly the imports
it declares, resolved by apps/harness/scene_hash.mjs's rules:

  - machine's env.hblDispatch           -> cart.hblDispatch
  - every other env.X: rom.X if rom exports it (the JS spreads `...rom` last),
    else machine.X if X is in the JS's explicit list (MACHINE_ENV),
    else a no-op returning what `undefined` converts to (0, NaN; an i64 throws).
  - env.hostMicros (the benchmark clock, docs/project/DECISIONS.md 2026-10-10) -> HOST_MICROS(),
    0 in the native host like the JS stub; the board firmware defines it.
  - env.diskReadBlock (the drive) -> host/disk.h, over `host_disk`: empty, so 0 as the
    stub, until the native host's --disk or the board firmware's DDR disk fills it.
"""

import argparse
import re
import sys
from pathlib import Path

import wasm_info
from host_bridges import BARD, VU, HOST_DEFAULTS, HOST_ENTRIES, KOS_DRIVE, KOS_FILE, MIRROR, MP3, NET, PAULA, POINTER_BOX, disk_app_bridge, export_table, input_bridge, mirror_bind
from host_scopes import SCOPES
from host_stereo import STEREO
from host_bridges import song_bridge

FPGA = Path(__file__).resolve().parent.parent
ROOT = FPGA.parent

# scene_hash.mjs boot(): the machine exports handed to the cart's env, verbatim.
MACHINE_ENV = [
    "hwVideoBase",
    "hwBlit",
    "hwRamBase",
    "hwRamTop",
    "hwRamSize",
    "hwRamUsed",
    "hwRamFree",
    "hwRamAlloc",
    "hwRamMark",
    "hwRamRelease",
    "hwRamAllocFailures",
    "hwRomRamBase",
    "hwRomRamTop",
    "hwRomRamSize",
    "hwRomRamUsed",
    "hwRomRamFree",
    "hwDeskAvailable",
    "hwAstro",
    "hwCaps",
]

# Imports whose time is NOT the machine's when the cycles build (fpga/cycles/)
# splits a frame: the cart's HBL handlers run inside hwRenderPlane but are cart
# work, and the blitter is RTL on the board, not cart work. The native host
# leaves the hooks empty.
SPANS = {"hblDispatch": "HOST_SPAN_CART", "hwBlit": "HOST_SPAN_BLIT"}
SPAN_HOOKS = """/* Span hooks: empty in the native host. fpga/cycles/prof.h (-include) defines them. */
#ifndef HOST_SPAN_ENTER
#define HOST_SPAN_ENTER(kind) ((void)0)
#define HOST_SPAN_LEAVE() ((void)0)
#endif
/* CHISEL's lazy wait (fpga/cycles/bchisel.h, -include'd on the board): empty in the native host. */
#ifndef HOST_CHISEL_SYNC
#define HOST_CHISEL_SYNC() ((void)0)
#endif
"""

# The board's hwBlit may return while CHISEL still runs (BLIT_ASYNC, a QUEUE: cycles/bchisel.h).
# The lazy-wait contract (docs/project/DECISIONS.md 2026-10-23): an entry waits for it first when it can touch
# memory a lazy op reads or writes -- the ROM (it draws and reads with the CPU), the drive (it may
# land a block in a lazy op's source), the arena's alloc/mark/release (alloc zeroes memory a
# released source may still be) -- and an HBL handler's lazy op is over before the compositor goes
# on. An entry that only returns a value touches no such memory and does not wait: the machine's
# region and arena getters, the ROM's constants and pointers. A per-call check cost rno_natrium
# 60 -> 54 fps on the board (a cart calling getters in its inner loops). hwBlit waits inside
# (bchisel_run), after its own setup.
GETTERS = {
    "hwVideoBase", "hwRamBase", "hwRamTop", "hwRamSize", "hwRamUsed", "hwRamFree", "hwRamAllocFailures",
    "hwRomRamBase", "hwRomRamTop", "hwRomRamSize", "hwRomRamUsed", "hwRomRamFree", "hwDeskAvailable", "hwCaps",
    "romScratchLen", "romScratchPtr", "deskDirEntryBytes", "deskDirMaxFiles", "deskDirCap", "deskDirPtr",
}  # fmt: skip
NO_SYNC = {"hwBlit"} | GETTERS

# Host-provided values with no wasm behind them: the import calls a hook macro,
# and the default is the JS stub's 0, so a host that defines nothing behaves as
# scene_hash.mjs does. The board firmware (-include) defines the real one.
HOOKS = {"hostMicros": ("u32", "HOST_MICROS")}
HOOK_DEFAULTS = """/* Value hooks: the stub's 0 in the native host. The board firmware (-include) defines them. */
#ifndef HOST_MICROS
#define HOST_MICROS() 0u
#endif
"""

# The drive (host/disk.h): sealed-loader.js's diskReadBlock, over the host_disk this file
# defines. Its RangeError (a dst outside memory) is a trap, as an exception out of the JS is.
DRIVE = {"diskReadBlock": ("u32", ["u32", "u32"])}
DRIVE_DEF = """/* The drive's disk (host/disk.h): none until the host or the firmware mounts one. */
host_disk_t host_disk;
/* KOS's C: (host/disk.h host_kos_drive_read): none until the native host's --c-image. */
host_disk_t host_cdisk;
/* ...and its writes (host/disk.h): none until --c-image (host/kos_cfile.c). */
uint32_t (*host_kos_file_hook)(uint8_t* mem, uint64_t mem_size, uint32_t req);
"""

DECL = re.compile(r"^(void|u32|u64|f32|f64) w2c_(env|machine|rom|cart)_(\w+)\(([^)]*)\);$", re.MULTILINE)
ZERO = {"u32": "0", "f32": "NAN", "f64": "NAN"}


def decls(header: Path, owner: str) -> dict[str, tuple[str, list[str]]]:
    """name -> (return type, parameter types after the instance) for one owner prefix."""
    out = {}
    for ret, who, name, params in DECL.findall(header.read_text()):
        if who == owner:
            out[name] = (ret, [p.strip() for p in params.split(",")[1:]])
    return out


def link_check(paths: dict[str, Path], pages: int) -> None:
    """Refuse what the JS host refuses: an env.memory import our memory cannot satisfy."""
    for who, path in paths.items():
        mem = wasm_info.memory_import(path.read_bytes())
        if mem and (mem[0] > pages or (mem[1] is not None and mem[1] < pages)):
            sys.exit(f"host_gen: LinkError: {who} wants env.memory {mem}, the host has {pages} pages")


def imports(headers: dict[str, Path]) -> dict[str, tuple[str, list[str], set[str]]]:
    """Every env.X any of the three modules imports, with one signature for all of them."""
    out: dict[str, tuple[str, list[str], set[str]]] = {}
    for who, h in headers.items():
        for name, (ret, params) in decls(h, "env").items():
            if name in out and out[name][:2] != (ret, params):
                sys.exit(f"host_gen: env.{name}: {who} and {out[name][2]} disagree on its type")
            out.setdefault(name, (ret, params, set()))[2].add(who)
    return out


def resolve(name: str, who: set[str], exports: dict[str, dict]) -> str | None:
    """Which instance serves env.<name>, or None for scene_hash.mjs's no-op stub."""
    if name == "hblDispatch":
        if who != {"machine"}:
            sys.exit(f"host_gen: env.hblDispatch imported by {who}; only the machine's resolves to the cart")
        return "cart"
    if name in exports["rom"]:
        return "rom"
    return "machine" if name in MACHINE_ENV else None


def forwarder(name: str, ret: str, params: list[str], target: str | None, exports: dict) -> str:
    args = "".join(f", {t} a{i}" for i, t in enumerate(params))
    head = f"{ret} w2c_env_{name}(struct w2c_env* e{args})"
    if name in HOOKS:
        want, macro = HOOKS[name]
        if target is not None or ret != want or params:
            sys.exit(f"host_gen: env.{name} must be the host hook {want} {name}(void), not {ret}{params} via {target}")
        return f"{head} {{ (void)e; return {macro}(); }}\n"
    if name in HOST_ENTRIES:  # the stream ring's, the audio mirror's: a hook macro each
        want_ret, want_params, macro = HOST_ENTRIES[name]
        if target is not None or (ret, params) != (want_ret, want_params):
            who = "audio mirror" if name in MIRROR else "Paula" if name in PAULA else "C: drive" if name in KOS_DRIVE else "C: writes" if name in KOS_FILE else "MP3 stream" if name in MP3 else "BARD queue" if name in BARD else "VU1 jobs" if name in VU else "pointer box" if name in POINTER_BOX else "network card" if name in NET else "scopes" if name in SCOPES else "stereo stream" if name in STEREO else "stream"
            sys.exit(f"host_gen: env.{name} must be the {who}'s {want_ret}{want_params}, not {ret}{params} via {target}")
        ret_kw = "" if ret == "void" else "return "
        return f"{head} {{ {ret_kw}{macro}({', '.join(['e', *(f'a{i}' for i in range(len(params)))])}); }}\n"
    if name in DRIVE:
        if target is not None or (ret, params) != DRIVE[name]:
            sys.exit(f"host_gen: env.{name} must be the drive's {DRIVE[name]}, not {ret}{params} via {target}")
        return (
            f"/* env.{name}: the drive, host/disk.h */\n{head} {{\n"
            "    HOST_CHISEL_SYNC(); /* the block may land in a lazy op's source */\n"
            "    int64_t n = host_disk_read(&host_disk, a0, a1, e->memory.data, e->memory.size);\n"
            "    if (n < 0) wasm_rt_trap(WASM_RT_TRAP_OOB); /* the JS's RangeError */\n"
            "    return (u32)n;\n}\n"
        )
    if target is None:
        unused = " ".join(f"(void)a{i};" for i in range(len(params)))
        if ret == "u64":  # BigInt(undefined) throws, so the JS host never returns from this
            body = "wasm_rt_trap(WASM_RT_TRAP_UNREACHABLE);"
        else:
            body = "return;" if ret == "void" else f"return {ZERO[ret]};"
        return f"/* env.{name}: scene_hash.mjs no-op stub */\n{head} {{ (void)e; {unused} {body} }}\n"
    if exports[target].get(name) != (ret, params):
        sys.exit(f"host_gen: env.{name} does not match {target}.{name}'s type")
    call = f"w2c_{target}_{name}(&e->{target}{''.join(f', a{i}' for i in range(len(params)))})"
    sync = "" if name in NO_SYNC or target == "cart" else "HOST_CHISEL_SYNC(); "
    if name in SPANS:
        if ret != "void":
            sys.exit(f"host_gen: env.{name} is timed as a span and must return void, not {ret}")
        after = "HOST_CHISEL_SYNC(); " if target == "cart" else ""
        return f"{head} {{ {sync}HOST_SPAN_ENTER({SPANS[name]}); {call}; {after}HOST_SPAN_LEAVE(); }}\n"
    return f"{head} {{ {sync}{'' if ret == 'void' else 'return '}{call}; }}\n"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--build", type=Path, required=True, help="build/host/<tag> (holds cart.h)")
    ap.add_argument("--cart", type=Path, required=True, help="the cart's .wasm")
    a = ap.parse_args()
    sys.path.insert(0, str(FPGA / "gen"))
    from memmap import SHARED_PAGES  # generated from machine/sdk/memmap.zig

    common = a.build.parent / "common"
    headers = {"machine": common / "machine.h", "rom": common / "rom.h", "cart": a.build / "cart.h"}
    wasms = {"machine": ROOT / "site/machine-video.wasm", "rom": ROOT / "site/rom.wasm", "cart": a.cart}
    link_check(wasms, SHARED_PAGES)
    exports = {who: decls(h, who) for who, h in headers.items()}
    rom_high = wasm_info.high_water(wasms["rom"].read_bytes()) or 0
    cart_high = wasm_info.high_water(a.cart.read_bytes()) or 0
    parts = [
        f"/* Generated by fpga/tools/host_gen.py for {a.cart.name}: do not edit. */",
        '#include <math.h>\n#include "host.h"\n#include "disk.h"\n',
        SPAN_HOOKS,
        HOOK_DEFAULTS,
        HOST_DEFAULTS,
        DRIVE_DEF,
        f"const uint32_t host_pages = {SHARED_PAGES}u;",
        f"const uint32_t host_rom_high = {rom_high:#x}u;",
        f"const uint32_t host_cart_high = {cart_high:#x}u;\n",
    ]
    for name, (ret, params, who) in sorted(imports(headers).items()):
        if name != "memory":
            parts.append(forwarder(name, ret, params, resolve(name, who, exports), exports))
    parts.append(export_table(exports["cart"]))
    parts.append(song_bridge(exports["cart"]))
    parts.append(input_bridge(exports["cart"]))
    parts.append(disk_app_bridge(exports["cart"]))
    parts.append(mirror_bind(exports["cart"]))
    (a.build / "env.c").write_text("\n".join(parts))


if __name__ == "__main__":
    main()
