#!/usr/bin/env python3
"""Print cycles, instructions, CPI, load-use stalls and redirect flushes for
every program the last regression ran (reads build/sim/<core>/<test>/stats.json).
Writes the same table to build/cpi_report.md."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
rows = {}
for f in sorted((ROOT / "build" / "sim").glob("*/*/stats.json")):
    core, test = f.parent.parent.name, f.parent.name
    rows.setdefault(test, {})[core] = json.loads(f.read_text())

lines = ["| program | instr | sc cycles | sc CPI | pipe cycles | pipe CPI | load-use stalls | redirects |",
         "|---|---:|---:|---:|---:|---:|---:|---:|"]
tot = {"sc": [0, 0], "pipe": [0, 0]}
for test in sorted(rows):
    if test.startswith("trap_") or test.startswith("random_misaligned"):
        continue
    r = rows[test]
    if "sc" not in r or "pipe" not in r:
        continue
    sc, pp = r["sc"], r["pipe"]
    for k, v in (("sc", sc), ("pipe", pp)):
        tot[k][0] += v["cycles"]
        tot[k][1] += v["retired"]
    if test.startswith("random_"):
        continue
    lines.append(f"| {test} | {pp['retired']} | {sc['cycles']} | {sc['cycles']/sc['retired']:.3f} | "
                 f"{pp['cycles']} | {pp['cycles']/pp['retired']:.3f} | {pp['load_use_stalls']} | "
                 f"{pp['redirect_flushes']} |")
if tot["pipe"][1]:
    lines.append("")
    lines.append(f"All non-trapping programs including random ({tot['pipe'][1]} instructions): "
                 f"sc CPI {tot['sc'][0]/tot['sc'][1]:.3f}, pipe CPI {tot['pipe'][0]/tot['pipe'][1]:.3f}")
text = "\n".join(lines) + "\n"
(ROOT / "build" / "cpi_report.md").write_text(text)
print(text)
