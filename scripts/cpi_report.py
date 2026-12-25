#!/usr/bin/env python3
"""Print cycles, instructions, CPI, load-use stalls and redirect flushes for
every program the last regression ran (reads build/sim/<core>/<test>/stats.json).
Writes the same tables to build/cpi_report.md.

The second table covers the memory benchmarks (benchmarks/*.c) and splits the
pipeline's CPI into where the cycles went. The pipeline cycle count should be
exactly

    cycles = instructions + 4 (pipeline fill) + load-use stalls + 2 x redirects
             + fetch stall cycles + data stall cycles

and the "formula" column checks that for every benchmark. With zero-latency
memory the last two are 0. After `make dram`, one more table per DRAM latency
shows the same split with the fixed-latency DRAM model in front of the core.
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILL = 4  # cycles before the first instruction reaches WB


def expected_pipe_cycles(s):
    return (s["retired"] + FILL + s["load_use_stalls"] + 2 * s["redirect_flushes"]
            + s.get("fetch_stall_cycles", 0) + s.get("data_stall_cycles", 0))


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

# Benchmarks on the pipeline with random memory delays (test_latency_bench).
# Same instructions, more cycles: the difference is time spent waiting.
slow = {}
for f in sorted((ROOT / "build" / "sim" / "pipe_jitter").glob("bench_*/stats.json")):
    slow[f.parent.name[len("bench_"):]] = json.loads(f.read_text())
if bench and slow:
    lines += ["", "Benchmarks on the pipeline with random memory delays (one seed):", "",
              "| benchmark | zero-latency cycles | random-latency cycles | slowdown |",
              "|---|---:|---:|---:|"]
    for name, _, pp in bench:
        if name in slow:
            s = slow[name]
            lines.append(f"| {name} | {pp['cycles']} | {s['cycles']} | {s['cycles']/pp['cycles']:.2f}x |")

# Benchmarks behind the fixed-latency DRAM model (make dram).
for d in sorted((ROOT / "build" / "sim").glob("pipe_dram*"), key=lambda p: int(p.name[len("pipe_dram"):])):
    runs = {f.parent.name[len("bench_"):]: json.loads(f.read_text())
            for f in sorted(d.glob("bench_*/stats.json"))}
    if not runs:
        continue
    lat = d.name[len("pipe_dram"):]
    lines += ["", f"Benchmarks with {lat}-cycle DRAM and no caches. CPI split into 1 per instruction "
              "plus cycles per instruction lost to each cause:", "",
              "| benchmark | instr | cycles | CPI | + load-use | + redirects | + fetch stalls "
              "| + data stalls | formula |",
              "|---|---:|---:|---:|---:|---:|---:|---:|---|"]
    for name, s in runs.items():
        n = s["retired"]
        diff = s["cycles"] - expected_pipe_cycles(s)
        lines.append(f"| {name} | {n} | {s['cycles']} | {s['cycles']/n:.3f} | "
                     f"{s['load_use_stalls']/n:.3f} | {2*s['redirect_flushes']/n:.3f} | "
                     f"{s['fetch_stall_cycles']/n:.3f} | {s['data_stall_cycles']/n:.3f} | "
                     f"{'ok' if diff == 0 else f'off by {diff}'} |")

text = "\n".join(lines) + "\n"
(ROOT / "build" / "cpi_report.md").write_text(text)
print(text)
