#!/usr/bin/env python3
"""Merge per-test functional coverage (build/sim/<core>/*/func_cov.json) and,
if present, Verilator code coverage (coverage.dat) into reports under
build/coverage/, one set per core."""
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "verification" / "lib"))
from coverage_model import merge, report  # noqa: E402

SIM = ROOT / "build" / "sim"
for core in ("sc", "pipe"):
    out = ROOT / "build" / "coverage" / core
    out.mkdir(parents=True, exist_ok=True)
    # "pipe" also takes in the runs with slow memory and caches.
    runs = [SIM / "sc"] if core == "sc" else [d for d in SIM.iterdir() if d.name != "sc"]

    jsons = sorted(str(f) for d in runs for f in d.glob("*/func_cov.json"))
    text, hit, total = report(merge(jsons))
    (out / "functional_coverage.md").write_text(text)
    print(f"[{core}] functional coverage: {hit}/{total} bins hit from {len(jsons)} runs")
    for line in text.splitlines():
        if line.startswith("- `"):
            print(f"[{core}]   missed:", line[2:])

    dats = sorted(str(f) for d in runs for f in d.glob("**/coverage.dat"))
    if dats and shutil.which("verilator_coverage"):
        merged = out / "merged.dat"
        subprocess.run(["verilator_coverage", "--write", str(merged), *dats], check=True)
        res = subprocess.run(["verilator_coverage", "--annotate", str(out / "annotated"),
                              "--annotate-min", "1", str(merged)],
                             capture_output=True, text=True, check=True)
        (out / "code_coverage_summary.txt").write_text(res.stdout)
        print(f"[{core}] code coverage:", res.stdout.strip().splitlines()[0])
    else:
        print(f"[{core}] no Verilator code coverage data (run with CF_CODE_COVERAGE=1)")
