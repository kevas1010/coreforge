#!/usr/bin/env python3
"""Draw docs/images/cpi_split.svg from benchmarks/results/sweep.csv: where each
benchmark's cycles go without caches, with an instruction cache, and with both,
at a fixed DRAM latency of 20 cycles.
"""
import csv
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
CONFIGS = [("none", "no cache"), ("icache", "I-cache"), ("both", "I + D"), ("both_wb", "I + D, write-back")]
FILL = 4
PARTS = [  # legend name, color, cycles
    ("base (1 per instruction)", "#257de0", lambda r: r["retired"] + FILL),
    ("load-use stalls", "#f47230", lambda r: r["load_use_stalls"]),
    ("redirects", "#00b894", lambda r: 2 * r["redirect_flushes"]),
    ("fetch stalls", "#f2a600", lambda r: r["fetch_stall_cycles"]),
    ("data stalls", "#ee7fac", lambda r: r["data_stall_cycles"]),
]

with (ROOT / "benchmarks" / "results" / "sweep.csv").open() as f:
    rows = [r for r in csv.DictReader(f) if r["dram"] == "fixed"]
runs = {(r["program"], r["config"]): {k: int(v) for k, v in r.items() if v.isdigit()} for r in rows}
programs = list(dict.fromkeys(r["program"] for r in rows))

plt.rcParams.update({"font.family": "sans-serif", "font.size": 10, "svg.hashsalt": "coreforge"})
fig, axes = plt.subplots(2, 3, figsize=(11, 5.4), sharex=True, sharey=True)
for ax, program in zip(axes.flat, programs):
    for y, (config, _) in enumerate(CONFIGS):
        r = runs[program, config]
        left = 0
        for name, color, cycles in PARTS:
            width = cycles(r) / r["retired"]
            ax.barh(y, width, left=left, height=0.6, color=color, edgecolor="white", linewidth=0.8,
                    label=name if y == 0 else None)
            left += width
        assert abs(left - r["cycles"] / r["retired"]) < 1e-9, f"{program} {config}: cycles not explained"
        ax.text(left + 0.4, y, f"{left:.2f}", va="center", color="#333333")
    ax.set_title(program, loc="left", fontweight="bold", fontsize=11)
    ax.set_yticks(range(len(CONFIGS)), [label for _, label in CONFIGS])
    ax.tick_params(length=0, colors="#555555")
    ax.set_axisbelow(True)
    ax.grid(axis="x", color="#e6e6e6", linewidth=0.8)
    ax.spines[:].set_visible(False)
axes[0, 0].invert_yaxis()
axes[0, 0].set_xlim(0, 1.12 * max(int(r["cycles"]) / int(r["retired"]) for r in rows))
for ax in axes[1]:
    ax.set_xlabel("cycles per instruction", color="#555555")
fig.legend(*axes[0, 0].get_legend_handles_labels(), loc="lower center", ncols=len(PARTS), frameon=False)
fig.tight_layout(rect=(0, 0.06, 1, 1))

out = ROOT / "docs" / "images" / "cpi_split.svg"
out.parent.mkdir(exist_ok=True)
fig.savefig(out, metadata={"Date": None}, facecolor="white")
print(f"wrote {out.relative_to(ROOT)}")
