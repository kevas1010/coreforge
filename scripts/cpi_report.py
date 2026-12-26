#!/usr/bin/env python3
"""Print cycles, instructions, CPI, load-use stalls and redirect flushes for
every program the last regression ran (reads build/sim/<core>/<test>/stats.json).
Writes the same tables to build/cpi_report.md.

The second table covers the memory benchmarks (benchmarks/*.c) and splits the
pipeline's CPI into where the cycles went. With today's zero-latency memory
the pipeline cycle count should be exactly

    cycles = instructions + 4 (pipeline fill) + load-use stalls + 2 x redirects

and the "formula" column checks that for every benchmark. The third table is
the pipeline behind fixed-latency DRAM, where fetch and data stall cycles join
the formula.
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILL = 4  # cycles before the first instruction reaches WB


def expected_pipe_cycles(s):
    return s["retired"] + FILL + s["load_use_stalls"] + 2 * s["redirect_flushes"]


rows = {}
for f in sorted((ROOT / "build" / "sim").glob("*/*/stats.json")):
    core, test = f.parent.parent.name, f.parent.name
    rows.setdefault(test, {})[core] = json.loads(f.read_text())

lines = ["| program | instr | sc cycles | sc CPI | pipe cycles | pipe CPI | load-use stalls | redirects |",
         "|---|---:|---:|---:|---:|---:|---:|---:|"]
bench = []
tot = {"sc": [0, 0], "pipe": [0, 0]}
for test in sorted(rows):
    if test.startswith("trap_") or test.startswith("random_misaligned"):
        continue
    r = rows[test]
    if "sc" not in r or "pipe" not in r:
        continue
    sc, pp = r["sc"], r["pipe"]
    if test.startswith("bench_"):
        bench.append((test[len("bench_"):], sc, pp))
        continue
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
    lines.append(f"All non-trapping test programs including random, benchmarks not counted ({tot['pipe'][1]} instructions): "
                 f"sc CPI {tot['sc'][0]/tot['sc'][1]:.3f}, pipe CPI {tot['pipe'][0]/tot['pipe'][1]:.3f}")

if bench:
    lines += ["", "Memory benchmarks. The last three numeric columns split the pipeline's CPI: "
              "1 per instruction, plus load-use stall cycles and redirect cycles per instruction "
              "(the 4 fill cycles round to 0.000 on programs this long).", "",
              "| benchmark | instr | loads | stores | mem ops / instr | load-use stalls | redirects "
              "| sc cycles | pipe cycles | pipe CPI | + load-use | + redirects | formula |",
              "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
    for name, sc, pp in bench:
        n = pp["retired"]
        loads, stores = pp.get("loads", 0), pp.get("stores", 0)
        diff = pp["cycles"] - expected_pipe_cycles(pp)
        check = "ok" if diff == 0 else f"off by {diff}"
        lines.append(f"| {name} | {n} | {loads} | {stores} | {(loads + stores)/n:.3f} | "
                     f"{pp['load_use_stalls']} | {pp['redirect_flushes']} | {sc['cycles']} | "
                     f"{pp['cycles']} | {pp['cycles']/n:.3f} | "
                     f"{pp['load_use_stalls']/n:.3f} | {2*pp['redirect_flushes']/n:.3f} | {check} |")

dram = []  # (program, latency, stats)
for f in (ROOT / "build" / "sim" / "pipe_ext").glob("dram*_*/stats.json"):
    latency, name = f.parent.name.removeprefix("dram").split("_", 1)
    dram.append((name, int(latency), json.loads(f.read_text())))
if dram:
    lines += ["", "Pipeline with fixed-latency DRAM and no cache. Each part is cycles per instruction, "
              "and base is the instruction itself plus the pipeline fill.", "",
              "| program | DRAM latency | cycles | CPI | base | load-use | redirects | fetch stalls | data stalls |",
              "|---|---:|---:|---:|---:|---:|---:|---:|---:|"]
    for name, latency, s in sorted(dram, key=lambda d: d[:2]):
        parts = (s["retired"] + FILL, s["load_use_stalls"], 2 * s["redirect_flushes"],
                 s["fetch_stall_cycles"], s["data_stall_cycles"])
        assert sum(parts) == s["cycles"], f"{name} at latency {latency}: cycles not explained"
        lines.append(f"| {name} | {latency} | {s['cycles']} | {s['cycles'] / s['retired']:.2f} | "
                     + " | ".join(f"{p / s['retired']:.2f}" for p in parts) + " |")

text = "\n".join(lines) + "\n"
(ROOT / "build" / "cpi_report.md").write_text(text)
print(text)
