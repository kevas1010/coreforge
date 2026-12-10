#!/usr/bin/env python3
"""Merge per-test functional coverage (build/sim/*/func_cov.json) and, if
present, Verilator code coverage (build/sim/*/coverage.dat) into reports
under build/coverage/."""
import glob
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "verification" / "lib"))
from coverage_model import merge, report  # noqa: E402

out = ROOT / "build" / "coverage"
out.mkdir(parents=True, exist_ok=True)

jsons = sorted(glob.glob(str(ROOT / "build" / "sim" / "*" / "func_cov.json")))
text, hit, total = report(merge(jsons))
(out / "functional_coverage.md").write_text(text)
print(f"functional coverage: {hit}/{total} bins hit from {len(jsons)} runs "
      f"-> {out / 'functional_coverage.md'}")
for line in text.splitlines():
    if line.startswith("- `"):
        print("  missed:", line[2:])

dats = sorted(glob.glob(str(ROOT / "build" / "sim" / "*" / "coverage.dat")))
if dats and shutil.which("verilator_coverage"):
    merged = out / "merged.dat"
    subprocess.run(["verilator_coverage", "--write", str(merged), *dats], check=True)
    ann = out / "annotated"
    res = subprocess.run(["verilator_coverage", "--annotate", str(ann), "--annotate-min", "1", str(merged)],
                         capture_output=True, text=True, check=True)
    (out / "code_coverage_summary.txt").write_text(res.stdout)
    print(res.stdout.strip())
else:
    print("no Verilator code coverage data (run with CF_CODE_COVERAGE=1)")
