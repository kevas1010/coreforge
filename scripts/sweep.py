#!/usr/bin/env python3
"""Run every benchmark across cache and DRAM configurations.

Writes one row per run to benchmarks/results/sweep.csv. Every run is the normal
lock-step test, so a wrong result stops the sweep. With fixed-latency DRAM the
stall cycles are also compared with the average-access-time formula.

Usage: python3 scripts/sweep.py [--jobs N] [--only <config>]
"""
import argparse
import csv
import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "verification" / "cocotb"))
import test_core as tc  # noqa: E402

DRAM_LATENCY = 20
MEMORIES = {"fixed": f"dram:{DRAM_LATENCY}", "rows": "rows"}


def config(icache=0, dcache=0, line=16, write_back=0):
    return {"PIPELINED": 1, "EXT_MEM": 1, "SHARED_PORT": 1, "ICACHE_BYTES": icache,
            "DCACHE_BYTES": dcache, "LINE_BYTES": line, "WRITE_BACK": write_back}


CONFIGS = {
    "none": config(),
    "icache": config(1024),
    "both": config(1024, 1024),
    "both_wb": config(1024, 1024, write_back=1),
    "both_256B": config(256, 256),
    "both_512B": config(512, 512),
    "both_2KB": config(2048, 2048),
    "both_4KB": config(4096, 4096),
    "both_line8": config(1024, 1024, line=8),
    "both_line32": config(1024, 1024, line=32),
}
tc.BUILDS.update({f"sweep_{name}": params for name, params in CONFIGS.items()})


def predicted_stalls(params, s):
    """(refill cycles, data stall cycles) from miss counts alone: every miss
    costs the latency plus one cycle per word, every single word the latency."""
    words = params["LINE_BYTES"] // 4
    line = DRAM_LATENCY + words
    fetch = s["icache_misses"] * line + s["fetch_arb_wait"]
    if not params["DCACHE_BYTES"]:
        data = (s["ram_loads"] + s["ram_stores"]) * DRAM_LATENCY
    elif params["WRITE_BACK"]:
        data = (s["load_misses"] + s["store_misses"] + s["writebacks"]) * line
    else:
        data = s["load_misses"] * line + s["ram_stores"] * DRAM_LATENCY
    return fetch, data + s["data_arb_wait"]


def build(name):
    tc.get_soc(f"sweep_{name}")


def run(job):
    name, memory, bench = job
    test = f"{memory}_{bench}"
    tc.run_program(tc.get_soc(f"sweep_{name}"), test, tc.PROGRAMS / f"{bench}.hex",
                   max_cycles=20_000_000, mem=MEMORIES[memory])
    s = json.loads((tc.SIM / f"sweep_{name}" / test / "stats.json").read_text())
    if memory == "fixed":
        fetch, data = predicted_stalls(CONFIGS[name], s)
        measured = s["data_stall_cycles"]
        assert abs(data - measured) <= 0.01 * measured + 50, f"{job}: data stalls {measured}, formula {data}"
        if CONFIGS[name]["ICACHE_BYTES"]:
            measured = s["icache_refill_cycles"]
            assert abs(fetch - measured) <= 0.01 * measured + 50, f"{job}: refill {measured}, formula {fetch}"
        s["formula_refill_cycles"], s["formula_data_stall_cycles"] = fetch, data
    return {"config": name, "dram": memory, "program": bench, "cpi": round(s["cycles"] / s["retired"], 4), **s}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--only", help="run one configuration and leave the CSV alone")
    args = ap.parse_args()
    names = [args.only] if args.only else list(CONFIGS)
    # Slowest first, so the long no-cache runs do not finish last on their own.
    jobs = sorted(((n, m, b) for n in names for m in MEMORIES for b in tc.BENCHMARKS),
                  key=lambda j: (j[2] != "matmul", names.index(j[0])))
    with ProcessPoolExecutor(args.jobs) as pool:
        list(pool.map(build, names))
        rows = list(pool.map(run, jobs))
    rows.sort(key=lambda r: (names.index(r["config"]), r["dram"], tc.BENCHMARKS.index(r["program"])))

    if args.only:
        for r in rows:
            print(r)
        return
    columns = list(dict.fromkeys(k for r in rows for k in r))
    out = ROOT / "benchmarks" / "results" / "sweep.csv"
    out.parent.mkdir(exist_ok=True)
    with out.open("w", newline="") as f:
        writer = csv.DictWriter(f, columns, restval="")
        writer.writeheader()
        writer.writerows(rows)
    print(f"{len(rows)} runs written to {out.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
