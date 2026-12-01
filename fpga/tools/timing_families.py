#!/usr/bin/env python3
"""timing_families.py REPORT [N]: a Vivado report_timing file's paths grouped by family.

A family is (source register, destination register) with the bit indices and replica suffixes dropped, so
64 bits of one bus are one line: its worst slack, its endpoint count, the worst path's logic levels, its
delay and its routing share. The closure work reads this before any RTL change (which family, how many
endpoints, logic or route), e.g. on tools/vivado_ooc.sh's INV=<ns> inventory (OUTDIR/inv.rpt).
"""

import re
import sys
from collections import defaultdict
from pathlib import Path


def family(pin: str) -> str:
    """A pin's register name without its bit index, its _reg tail and any replica suffix."""
    name = re.sub(r"_reg.*$", "", re.sub(r"/[A-Z0-9\[\]]+$", "", pin))
    return re.sub(r"\[\d+\]|_\d+$", "", name)


def paths(text: str) -> list[dict[str, str]]:
    out = []
    for block in re.split(r"\nSlack ", text)[1:]:
        fields = {
            "slack": r":\s+(-?[\d.]+)ns",
            "src": r"Source:\s+(\S+)",
            "dst": r"Destination:\s+(\S+)",
            "levels": r"Logic Levels:\s+(\d+)",
            "delay": r"Data Path Delay:\s+([\d.]+)ns",
            "route": r"route [\d.]+ns \(([\d.]+)%\)",
            "group": r"Path Group:\s+(\S+)",
            "type": r"Path Type:\s+(\S+)",
        }
        found = {k: re.search(v, block) for k, v in fields.items()}
        if found["slack"] and found["src"] and found["dst"] and "Requirement" in block:
            out.append({k: m.group(1) if m else "" for k, m in found.items()})
    return out


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    limit = int(argv[2]) if len(argv) > 2 else 40
    groups: dict[tuple[str, str], list[dict[str, str]]] = defaultdict(list)
    for p in paths(Path(argv[1]).read_text()):
        if p["type"] == "Setup":
            groups[(family(p["src"]), family(p["dst"]))].append(p)
    ranked = sorted(groups.items(), key=lambda kv: min(float(p["slack"]) for p in kv[1]))
    print(f"{sum(len(v) for v in groups.values())} paths, {len(groups)} families")
    for (src, dst), members in ranked[:limit]:
        worst = min(members, key=lambda p: float(p["slack"]))
        print(
            f"{float(worst['slack']):7.3f} n={len(members):4d} lv={worst['levels']:>2} {worst['delay']:>6}ns "
            f"route {float(worst['route'] or 0):2.0f}% {worst['group'][-8:]:>8}  {src[-56:]} -> {dst[-56:]}"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
