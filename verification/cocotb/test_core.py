"""pytest entry point for the CoreForge regression.

Every core-level test runs twice, once per core:
    [sc]   single-cycle core (milestone 1)
    [pipe] five-stage pipelined core (milestone 2), zero-latency memory

The pipeline runs again with caches and slower memory (BUILDS below):
test_rtl_latency (cf_mem_resp), test_latency (random Python model) and
test_dram (fixed-latency Python model). test_icache_unit and test_dcache_unit
test the caches on their own.

    pytest verification/cocotb -v                   # full regression
    pytest verification/cocotb -k "pipe"            # pipelined core only
    pytest verification/cocotb -k "directed"        # just the directed tests
    pytest verification/cocotb -k "bench"           # just the memory benchmarks
    CF_RANDOM_SEEDS=500 pytest verification/cocotb -k random
    CF_LATENCY_SEEDS=100 pytest verification/cocotb -k test_latency
    CF_DRAM_LATENCIES=10,20,50 pytest verification/cocotb -k test_dram
    CF_NO_ASSERT=1 pytest verification/cocotb       # testbench checks only, SVA off
    CF_WAVES=1 pytest verification/cocotb -k "directed and mem and pipe"   # dump waves

Each program runs in its own simulator process (fresh memory, fresh state).
Per-run artefacts go to build/sim/<core>/<test-name>/: sim log, coverage
JSON, cycle statistics, and dump.vcd when CF_WAVES=1.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest
from cocotb.runner import get_runner

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "verification" / "lib")]

import rv32i_enc as enc  # noqa: E402
from random_program import generate  # noqa: E402

BUILD = ROOT / "build"
PROGRAMS = BUILD / "programs"
SIM = BUILD / "sim"
WAVES = os.environ.get("CF_WAVES", "0") == "1"
NO_ASSERT = os.environ.get("CF_NO_ASSERT", "0") == "1"
COVERAGE = os.environ.get("CF_CODE_COVERAGE", "0") == "1"
RANDOM_SEEDS = int(os.environ.get("CF_RANDOM_SEEDS", "100"))
RANDOM_LEN = int(os.environ.get("CF_RANDOM_LEN", "400"))
LATENCY_SEEDS = int(os.environ.get("CF_LATENCY_SEEDS", "3"))
DRAM_LATENCIES = [int(n) for n in os.environ.get("CF_DRAM_LATENCIES", "20").split(",")]

# The simulator process imports the tb_*.py modules from this directory.
os.environ["PYTHONPATH"] = os.pathsep.join(
    [str(Path(__file__).parent)] + [p for p in os.environ.get("PYTHONPATH", "").split(os.pathsep) if p])

RTL = [ROOT / p for p in (ROOT / "scripts" / "rtl_files.txt").read_text().split()]
SVA = [ROOT / "verification" / "sva" / "cf_core_sc_sva.sv",
       ROOT / "verification" / "sva" / "cf_core_pipe_sva.sv"]
RTL_LATENCY = 3
EXT = {"PIPELINED": 1, "EXT_MEM": 1}
CACHES = {"PIPELINED": 1, "ICACHE_BYTES": 1024, "DCACHE_BYTES": 1024, "SHARED_PORT": 1}
BUILDS = {  # cf_soc parameters
    "sc": {"PIPELINED": 0},
    "pipe": {"PIPELINED": 1},
    "pipe_lat": {"PIPELINED": 1, "MEM_LATENCY": RTL_LATENCY},
    "cached_lat": {**CACHES, "MEM_LATENCY": RTL_LATENCY},
    "pipe_ext": EXT,
    "icache_ext": {**EXT, "ICACHE_BYTES": 1024},
    "cached_ext": {**CACHES, **EXT},
    "wback_ext": {**CACHES, **EXT, "WRITE_BACK": 1},
}


def _build(toplevel: str, sources, build_dir: Path, parameters=None):
    runner = get_runner("verilator")
    args = ["--no-assert" if NO_ASSERT else "--assert", "-Wno-fatal", "--x-assign", "unique", "--x-initial", "unique"]
    if WAVES:
        args += ["--trace-structs"]
    if COVERAGE:
        args += ["--coverage-line", "--coverage-toggle", "--coverage-user"]
    runner.build(
        verilog_sources=[str(s) for s in sources],
        hdl_toplevel=toplevel,
        build_dir=str(build_dir),
        build_args=args,
        waves=WAVES,
        always=False,
        parameters=parameters or {},
    )
    return runner


_RUNNERS: dict = {}


def get_soc(name: str):
    if name not in _RUNNERS:
        build_dir = BUILD / "verilator_soc" / f"{name}_{'waves' if WAVES else 'nowaves'}{'_noassert' if NO_ASSERT else ''}"
        _RUNNERS[name] = (name, _build("cf_soc", RTL + SVA, build_dir, BUILDS[name]))
    return _RUNNERS[name]


@pytest.fixture(scope="session", params=["sc", "pipe"])
def soc_runner(request):
    return get_soc(request.param)


@pytest.fixture(scope="session")
def programs():
    subprocess.run(["make", "-s", "-C", str(ROOT / "verification" / "programs")], check=True)
    return PROGRAMS


def write_hex(path: Path, words) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(f"{w & 0xFFFF_FFFF:08x}\n" for w in words))
    return path


def run_program(core_runner, name: str, hex_path: Path, expect: str = "pass",
                console: str | None = None, max_cycles: int = 200000, mem: str = "rtl:0"):
    core, runner = core_runner
    test_dir = SIM / core / name
    test_dir.mkdir(parents=True, exist_ok=True)
    env = {
        "CF_HEX": str(hex_path),
        "CF_EXPECT": expect,
        "CF_MAX_CYCLES": str(max_cycles),
        "CF_COV_OUT": str(test_dir / "func_cov.json"),
        "CF_STATS_OUT": str(test_dir / "stats.json"),
        "CF_SOC": json.dumps(BUILDS[core]),
        "CF_MEM": mem,
    }
    if console:
        env["CF_CONSOLE"] = console
    results = runner.test(
        hdl_toplevel="cf_soc",
        test_module="tb_core",
        test_dir=str(test_dir),
        test_args=["+verilator+rand+reset+2", "+verilator+seed+1"],
        plusargs=[f"+HEX={hex_path}"],
        extra_env=env,
        waves=WAVES,
    )
    _check_results(results)


def _check_results(results_xml):
    import xml.etree.ElementTree as ET
    tree = ET.parse(results_xml)
    cases = list(tree.iter("testcase"))
    assert cases, "simulation produced no test results (crash or assertion abort?)"
    for case in cases:
        failure = case.find("failure")
        assert failure is None, failure.get("message") or "cocotb test failed"


# ---------------------------------------------------------------------------
# Directed programs (assembled by GCC from verification/programs/)
# ---------------------------------------------------------------------------
DIRECTED = ["alu", "branch", "jump", "mem", "upper", "hazards", "memwait"]


@pytest.mark.parametrize("name", DIRECTED)
def test_directed(soc_runner, programs, name):
    run_program(soc_runner, f"directed_{name}", programs / f"{name}.hex")


def test_c_sort(soc_runner, programs):
    run_program(soc_runner, "c_sort", programs / "sort.hex", console="sort ok, checksum=0x")


# ---------------------------------------------------------------------------
# Memory benchmarks (benchmarks/*.c). Each checks its own result and prints
# "<name> ok" on the console. They are longer than the directed tests, so
# they get a bigger cycle budget. `make bench` runs only these.
# ---------------------------------------------------------------------------
BENCHMARKS = ["seq_sum", "stride", "ptr_chase", "matmul", "small_loop", "big_loop"]


@pytest.mark.parametrize("name", BENCHMARKS)
def test_bench(soc_runner, programs, name):
    run_program(soc_runner, f"bench_{name}", programs / f"{name}.hex",
                console=f"{name} ok, checksum=0x", max_cycles=500_000)


# ---------------------------------------------------------------------------
# Trap programs: each must halt with the right cause and change no state.
# ---------------------------------------------------------------------------
TRAPS = {
    "illegal_all_zero": ([0x0000_0000], 2),
    "illegal_all_ones": ([0xFFFF_FFFF], 2),
    "illegal_csrrw": ([0x3400_9073], 2),                     # csrrw x0, mscratch, x1
    "illegal_bad_funct7": ([enc.alu_r("add", 1, 2, 3) | (1 << 25)], 2),
    "illegal_slli_funct7": ([enc.shift_i("slli", 1, 2, 3) | (0x20 << 25)], 2),
    "illegal_branch_f3": ([enc.branch("beq", 0, 0, 8) | (2 << 12)], 2),
    "illegal_jalr_f3": ([enc.jalr(1, 0, 0) | (1 << 12)], 2),
    "illegal_fence_i": ([0x0000_100F], 2),
    "load_lw_misaligned": (enc.li(5, 0x8001) + [enc.load("lw", 6, 5, 0)], 4),
    "load_lh_misaligned": (enc.li(5, 0x8003) + [enc.load("lh", 6, 5, 0)], 4),
    "store_sw_misaligned": (enc.li(5, 0x8002) + [enc.store("sw", 6, 5, 0)], 6),
    "store_sh_misaligned": (enc.li(5, 0x8001) + [enc.store("sh", 6, 5, 0)], 6),
    # Misaligned stores aimed at the console: if the store leaked out, the
    # console would print and the test would fail.
    "store_sw_misaligned_console": (enc.li(5, 0x1000_0002) + [enc.store("sw", 29, 5, 0)], 6),
    "store_sh_misaligned_console": (enc.li(5, 0x1000_0001) + [enc.store("sh", 29, 5, 0)], 6),
    "jal_misaligned": ([enc.jal(1, 6)], 0),
    "jalr_misaligned": (enc.li(5, 0x102) + [enc.jalr(1, 5, 0)], 0),
    "branch_misaligned": ([enc.branch("beq", 0, 0, 6)], 0),
}


def trap_hex(name: str) -> Path:
    words, _ = TRAPS[name]
    # x28 = console address, x29 = 'X'. The store after the faulting
    # instruction must never happen: if it does, the console output differs
    # from the reference model's and the test fails.
    prologue = enc.li(28, 0x1000_0000) + enc.li(29, ord("X"))
    shadow = [enc.store("sb", 29, 28, 0)]
    return write_hex(BUILD / "trap_programs" / f"{name}.hex",
                     prologue + [enc.NOP] + words + shadow + [enc.ECALL])


@pytest.mark.parametrize("name", list(TRAPS))
def test_trap(soc_runner, name):
    run_program(soc_runner, f"trap_{name}", trap_hex(name), expect=f"trap:{TRAPS[name][1]}")


def test_ebreak_halts(soc_runner):
    hex_path = write_hex(BUILD / "trap_programs" / "ebreak.hex", enc.li(10, 0) + [enc.EBREAK, 0])
    run_program(soc_runner, "ebreak_halts", hex_path, expect="halt")


def test_branch_not_taken_misaligned_target_ok(soc_runner):
    # A NOT-taken branch with a misaligned offset must not trap: the target
    # is only checked when the branch is taken.
    words = [enc.alu_i("addi", 1, 0, 1), enc.branch("beq", 1, 0, 6), enc.ECALL]
    hex_path = write_hex(BUILD / "trap_programs" / "branch_nt_misaligned.hex", words)
    run_program(soc_runner, "branch_nt_misaligned_ok", hex_path, expect="halt")


# ---------------------------------------------------------------------------
# Constrained-random programs
# ---------------------------------------------------------------------------
@pytest.mark.parametrize("seed", range(RANDOM_SEEDS))
def test_random(soc_runner, seed):
    words = generate(seed, RANDOM_LEN)
    hex_path = write_hex(BUILD / "random_programs" / f"seed{seed}.hex", words)
    run_program(soc_runner, f"random_seed{seed}", hex_path, expect="halt")


@pytest.mark.parametrize("seed", range(10))
def test_random_misaligned(soc_runner, seed):
    # Misaligned offsets are mixed in, so the program usually traps partway.
    # Lock-step comparison still checks every instruction before the trap and
    # the trap cause itself.
    words = generate(10_000 + seed, RANDOM_LEN, misaligned=True)
    hex_path = write_hex(BUILD / "random_programs" / f"mis_seed{seed}.hex", words)
    run_program(soc_runner, f"random_misaligned_seed{seed}", hex_path, expect="any")


# ---------------------------------------------------------------------------
# The pipeline with slower memory, with and without caches
# ---------------------------------------------------------------------------
C_PROGRAMS = ["sort"] + BENCHMARKS
EXT_BUILDS = ["pipe_ext", "icache_ext", "cached_ext", "wback_ext"]


@pytest.mark.parametrize("build", ["pipe_lat", "cached_lat"])
@pytest.mark.parametrize("name", DIRECTED + C_PROGRAMS)
def test_rtl_latency(programs, name, build):
    run_program(get_soc(build), name, programs / f"{name}.hex",
                max_cycles=1_000_000, mem=f"rtl:{RTL_LATENCY}")


# matmul runs about 100,000 instructions per seed and has no memory pattern the
# others lack, so it gets a tenth of the seeds.
@pytest.mark.parametrize("build", EXT_BUILDS)
@pytest.mark.parametrize("name", DIRECTED + C_PROGRAMS)
def test_latency(programs, name, build):
    seeds = max(1, LATENCY_SEEDS // 10) if name == "matmul" else LATENCY_SEEDS
    run_program(get_soc(build), f"random_{name}", programs / f"{name}.hex",
                max_cycles=2_000_000, mem=f"random:0:{seeds}")


@pytest.mark.parametrize("build", EXT_BUILDS)
@pytest.mark.parametrize("seed", range(20))
def test_latency_random_program(seed, build):
    hex_path = write_hex(BUILD / "random_programs" / f"lat_seed{seed}.hex",
                         generate(seed, RANDOM_LEN, misaligned=seed % 4 == 0))
    run_program(get_soc(build), f"random_seed{seed}", hex_path, expect="any",
                mem=f"random:{seed * 1000}:{LATENCY_SEEDS}")


@pytest.mark.parametrize("build", ["pipe_ext", "cached_ext"])
@pytest.mark.parametrize("name", list(TRAPS))
def test_latency_trap(name, build):
    run_program(get_soc(build), f"random_trap_{name}", trap_hex(name),
                expect=f"trap:{TRAPS[name][1]}", mem=f"random:0:{LATENCY_SEEDS}")


@pytest.mark.parametrize("latency", DRAM_LATENCIES)
@pytest.mark.parametrize("name", DIRECTED + C_PROGRAMS)
def test_dram(programs, name, latency):
    run_program(get_soc("pipe_ext"), f"dram{latency}_{name}", programs / f"{name}.hex",
                max_cycles=20_000_000, mem=f"dram:{latency}")


# Both caches in front of DRAM with row buffers.
@pytest.mark.parametrize("build", ["cached_ext", "wback_ext"])
@pytest.mark.parametrize("name", C_PROGRAMS)
def test_dram_rows(programs, name, build):
    run_program(get_soc(build), f"rows_{name}", programs / f"{name}.hex", max_cycles=20_000_000, mem="rows")


# ---------------------------------------------------------------------------
# Cache unit tests
# ---------------------------------------------------------------------------
def run_cache_unit(module: str, size: int, line: int, write_back: int = 0):
    params = {"BYTES": size, "LINE_BYTES": line}
    if module == "dcache":
        params["WRITE_BACK"] = write_back
    name = f"{module}_{size}_{line}{'_wb' if write_back else ''}"
    runner = _build(f"cf_{module}", [ROOT / f"rtl/mem/cf_{module}.sv"], BUILD / "verilator_cache" / name, params)
    test_dir = SIM / "cache_unit" / name
    test_dir.mkdir(parents=True, exist_ok=True)
    _check_results(runner.test(
        hdl_toplevel=f"cf_{module}", test_module=f"tb_{module}", test_dir=str(test_dir), waves=WAVES,
        test_args=["+verilator+rand+reset+2", "+verilator+seed+1"],
        extra_env={"CF_CACHE_BYTES": str(size), "CF_LINE_BYTES": str(line), "CF_WRITE_BACK": str(write_back)}))


GEOMETRIES = [(1024, 16), (256, 8), (512, 32)]


@pytest.mark.parametrize("size,line", GEOMETRIES)
def test_icache_unit(size, line):
    run_cache_unit("icache", size, line)


@pytest.mark.parametrize("write_back", [0, 1])
@pytest.mark.parametrize("size,line", GEOMETRIES)
def test_dcache_unit(size, line, write_back):
    run_cache_unit("dcache", size, line, write_back)


# ---------------------------------------------------------------------------
# ALU unit test
# ---------------------------------------------------------------------------
def test_alu_unit():
    runner = _build("cf_alu", [ROOT / "rtl/core/cf_pkg.sv", ROOT / "rtl/core/cf_alu.sv"],
                    BUILD / "verilator_alu")
    test_dir = SIM / "alu_unit"
    test_dir.mkdir(parents=True, exist_ok=True)
    results = runner.test(hdl_toplevel="cf_alu", test_module="tb_alu", test_dir=str(test_dir),
                          )
    _check_results(results)
