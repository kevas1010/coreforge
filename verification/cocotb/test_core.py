"""pytest entry point for the CoreForge regression.

Every core-level test runs twice, once per core:
    [sc]   single-cycle core (milestone 1)
    [pipe] five-stage pipelined core (milestone 2)

    pytest verification/cocotb -v                   # full regression
    pytest verification/cocotb -k "pipe"            # pipelined core only
    pytest verification/cocotb -k "directed"        # just the directed tests
    pytest verification/cocotb -k "bench"           # just the memory benchmarks
    CF_RANDOM_SEEDS=500 pytest verification/cocotb -k random
    CF_NO_ASSERT=1 pytest verification/cocotb       # testbench checks only, SVA off
    CF_WAVES=1 pytest verification/cocotb -k "directed and mem and pipe"   # dump waves
    pytest verification/cocotb -k latency           # pipeline with slow, random-latency memory
    CF_LATENCY_SEEDS=100 pytest verification/cocotb -k latency

Each program runs in its own simulator process (fresh memory, fresh state).
Per-run artefacts go to build/sim/<core>/<test-name>/: sim log, coverage
JSON, cycle statistics, and dump.vcd when CF_WAVES=1.
"""

from __future__ import annotations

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
LATENCY_SEEDS = int(os.environ.get("CF_LATENCY_SEEDS", "10"))

# The simulator process imports the tb_*.py modules from this directory.
os.environ["PYTHONPATH"] = os.pathsep.join(
    [str(Path(__file__).parent)] + [p for p in os.environ.get("PYTHONPATH", "").split(os.pathsep) if p])

RTL = [ROOT / p for p in (ROOT / "scripts" / "rtl_files.txt").read_text().split()]
SVA = [ROOT / "verification" / "sva" / "cf_core_sc_sva.sv",
       ROOT / "verification" / "sva" / "cf_core_pipe_sva.sv"]
CORES = {"sc": 0, "pipe": 1}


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


def soc_build(core: str, mem_latency: int = 0):
    """Build (once per session) the SoC for one core. The returned name is
    also the directory under build/sim/ that its runs write to."""
    name = core if mem_latency == 0 else f"{core}_lat{mem_latency}"
    if name not in _RUNNERS:
        build_dir = BUILD / "verilator_soc" / f"{name}_{'waves' if WAVES else 'nowaves'}{'_noassert' if NO_ASSERT else ''}"
        _RUNNERS[name] = (name, _build("cf_soc", RTL + SVA, build_dir,
                                       {"PIPELINED": CORES[core], "MEM_LATENCY": mem_latency}))
    return _RUNNERS[name]


@pytest.fixture(scope="session", params=list(CORES))
def soc_runner(request):
    return soc_build(request.param)


@pytest.fixture(scope="session")
def programs():
    subprocess.run(["make", "-s", "-C", str(ROOT / "verification" / "programs")], check=True)
    return PROGRAMS


def write_hex(path: Path, words) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(f"{w & 0xFFFF_FFFF:08x}\n" for w in words))
    return path


def run_program(core_runner, name: str, hex_path: Path, expect: str = "pass",
                console: str | None = None, max_cycles: int = 200000,
                jitter: int | None = None, sim_dir: str | None = None,
                dram_latency: int | None = None):
    core, runner = core_runner
    test_dir = SIM / (sim_dir or core) / name
    test_dir.mkdir(parents=True, exist_ok=True)
    env = {
        "CF_HEX": str(hex_path),
        "CF_EXPECT": expect,
        "CF_MAX_CYCLES": str(max_cycles),
        "CF_COV_OUT": str(test_dir / "func_cov.json"),
        "CF_STATS_OUT": str(test_dir / "stats.json"),
        "CF_CORE": core,
    }
    if console:
        env["CF_CONSOLE"] = console
    if jitter is not None:
        env["CF_MEM_JITTER"] = str(jitter)
    if dram_latency is not None:
        env["CF_DRAM_LATENCY"] = str(dram_latency)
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
DIRECTED = ["alu", "branch", "jump", "mem", "upper", "hazards"]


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
# Slow memory (pipeline only). Memory latency changes when instructions
# retire, never what they do, so every program must still match the reference
# model in lock-step. These runs write to build/sim/pipe_jitter/ and
# build/sim/pipe_lat3/, so `make cpi` keeps reporting the zero-latency numbers.
# ---------------------------------------------------------------------------
LATENCY_PROGRAMS = DIRECTED + ["sort"]


@pytest.mark.parametrize("seed", range(LATENCY_SEEDS))
@pytest.mark.parametrize("name", LATENCY_PROGRAMS)
def test_latency_program(programs, name, seed):
    run_program(soc_build("pipe"), f"{name}_seed{seed}", programs / f"{name}.hex",
                jitter=seed, sim_dir="pipe_jitter")


@pytest.mark.parametrize("seed", range(3 * LATENCY_SEEDS))
def test_latency_random(seed):
    words = generate(seed, RANDOM_LEN)
    hex_path = write_hex(BUILD / "random_programs" / f"seed{seed}.hex", words)
    run_program(soc_build("pipe"), f"random_seed{seed}", hex_path, expect="halt",
                jitter=1000 + seed, sim_dir="pipe_jitter")


@pytest.mark.parametrize("name", list(TRAPS))
def test_latency_trap(name):
    run_program(soc_build("pipe"), f"trap_{name}", trap_hex(name), expect=f"trap:{TRAPS[name][1]}",
                jitter=2000 + list(TRAPS).index(name), sim_dir="pipe_jitter")


@pytest.mark.parametrize("name", BENCHMARKS)
def test_latency_bench(programs, name):
    run_program(soc_build("pipe"), f"bench_{name}", programs / f"{name}.hex",
                console=f"{name} ok, checksum=0x", jitter=3000, sim_dir="pipe_jitter",
                max_cycles=5_000_000)


@pytest.mark.parametrize("name", LATENCY_PROGRAMS)
def test_latency_fixed3(programs, name):
    # The SystemVerilog responder on its own, at a fixed 3-cycle latency.
    run_program(soc_build("pipe", mem_latency=3), name, programs / f"{name}.hex")


# ---------------------------------------------------------------------------
# Fixed-latency DRAM timing model in front of the pipeline (DramModel in
# tb_core.py). The directed and C programs run at 20 cycles in every
# regression. The benchmark sweep is long, so it only runs with
# CF_DRAM_SWEEP=1 (`make dram`), and writes to build/sim/pipe_dram<L>/.
# ---------------------------------------------------------------------------
DRAM_SWEEP = os.environ.get("CF_DRAM_SWEEP", "0") == "1"
DRAM_LATENCIES = [int(x) for x in os.environ.get("CF_DRAM_LATENCIES", "10,20,50").split(",")]


@pytest.mark.parametrize("name", LATENCY_PROGRAMS)
def test_dram_program(programs, name):
    run_program(soc_build("pipe"), name, programs / f"{name}.hex",
                dram_latency=20, sim_dir="pipe_dram20", max_cycles=1_000_000)


@pytest.mark.skipif(not DRAM_SWEEP, reason="long; run with CF_DRAM_SWEEP=1 or make dram")
@pytest.mark.parametrize("name", BENCHMARKS)
@pytest.mark.parametrize("latency", DRAM_LATENCIES)
def test_dram_sweep(programs, latency, name):
    run_program(soc_build("pipe"), f"bench_{name}", programs / f"{name}.hex",
                console=f"{name} ok, checksum=0x", dram_latency=latency,
                sim_dir=f"pipe_dram{latency}", max_cycles=20_000_000)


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
