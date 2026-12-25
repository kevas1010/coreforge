"""cocotb testbench for both CoreForge cores (top level cf_soc).

One generic test, `lockstep`, runs whatever program the runner loaded with
+HEX=<file>. Every cycle in which an instruction retires, it compares the RTL retirement
trace against the Python reference model. Cycles with no retirement (pipeline
bubbles) are skipped, so the same test works for the single-cycle and the
pipelined core. Settings come from environment variables that
test_core.py sets for each program:

  CF_HEX          program image (same file the RTL loaded)
  CF_EXPECT       "pass"     program must end with ECALL and a0 == 0
                  "halt"     program must end with ECALL/EBREAK (any a0)
                  "trap:<n>" program must trap with mcause n
                  "any"      halt or trap are both fine (lock-step still checked)
  CF_MAX_CYCLES   cycle budget (default 200000)
  CF_COV_OUT      optional path for this run's functional coverage JSON
  CF_CONSOLE      optional expected console text (substring match)
  CF_STATS_OUT    optional path for cycle/instruction/stall/load/store counts (JSON)
  CF_MEM_JITTER   optional seed: delay the pipeline's memory at random (see
                  MemJitter below). Unset means zero-latency memory.
"""

from __future__ import annotations

import json
import os
import random
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "reference_model"), str(ROOT / "verification" / "lib")]

from coverage_model import Coverage  # noqa: E402
from rv32i_iss import RV32ISS, Trap  # noqa: E402

FIELDS = [  # (RTL port, Retire attribute)
    ("ret_pc", "pc"), ("ret_insn", "insn"), ("ret_rd", "rd"),
    ("ret_rd_wdata", "rd_wdata"), ("ret_next_pc", "next_pc"),
    ("ret_mem_addr", "mem_addr"), ("ret_mem_rmask", "mem_rmask"),
    ("ret_mem_wmask", "mem_wmask"), ("ret_mem_wdata", "mem_wdata"),
]


PORTS = ("imem", "dmem")


class MemJitter:
    """Random memory delays for the pipelined core.

    Each cycle, for each port, it decides whether the responder may accept a
    request (accept_en) and whether it may deliver a response (resp_en). Low
    accept_en makes a request wait for ready; low resp_en stretches the time
    to the response. The odds are picked per run from the seed, so some runs
    are nearly zero latency and some average several cycles per access. The
    single-cycle core ignores these inputs."""

    def __init__(self, dut, seed: int):
        self.dut = dut
        self.rng = random.Random(seed)
        self.p = {port: (self.rng.uniform(0.5, 1.0),     # chance accept_en is high
                         self.rng.uniform(0.15, 0.95))   # chance resp_en is high
                  for port in PORTS}

    async def run(self) -> None:
        while True:
            for port, (p_acc, p_resp) in self.p.items():
                getattr(self.dut, f"{port}_accept_en").value = int(self.rng.random() < p_acc)
                getattr(self.dut, f"{port}_resp_en").value = int(self.rng.random() < p_resp)
            await FallingEdge(self.dut.clk)


def memory_full_speed(dut) -> None:
    for port in PORTS:
        getattr(dut, f"{port}_accept_en").value = 1
        getattr(dut, f"{port}_resp_en").value = 1


async def reset(dut) -> None:
    dut.rst.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst.value = 0


@cocotb.test()
async def lockstep(dut):
    hex_path = os.environ["CF_HEX"]
    expect = os.environ.get("CF_EXPECT", "pass")
    max_cycles = int(os.environ.get("CF_MAX_CYCLES", "200000"))

    iss = RV32ISS()
    iss.load_hex(hex_path)
    cov = Coverage()
    console = bytearray()

    memory_full_speed(dut)
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset(dut)
    if os.environ.get("CF_MEM_JITTER"):
        cocotb.start_soon(MemJitter(dut, int(os.environ["CF_MEM_JITTER"])).run())

    retired = 0
    trap_seen = None
    last_pc = 0  # PC of the newest instruction that retired or trapped
    stalls = 0
    flushes = 0
    loads = 0
    stores = 0  # includes console stores
    for cycle in range(max_cycles):
        # Sample mid-cycle, once all combinational logic has settled
        # (ReadOnly), before the rising edge that commits the instruction.
        await ReadOnly()
        if int(dut.halted.value):
            break

        if int(dut.console_valid.value):
            console.append(int(dut.console_data.value))
        stalls += int(dut.stall_load_use.value)
        flushes += int(dut.flush_redirect.value)

        regs_before = list(iss.regs)
        if int(dut.ret_valid.value):
            try:
                ref = iss.step()
            except Trap as t:
                raise AssertionError(
                    f"cycle {cycle}: RTL retired pc=0x{int(dut.ret_pc.value):08x} "
                    f"but the reference model trapped (cause {t.cause})") from None
            for port, attr in FIELDS:
                got = int(getattr(dut, port).value)
                want = getattr(ref, attr)
                if got != want:
                    raise AssertionError(
                        f"cycle {cycle} pc=0x{ref.pc:08x} insn=0x{ref.insn:08x} "
                        f"({ref.mnemonic}): {port} RTL=0x{got:x} REF=0x{want:x}")
            cov.sample(ref, regs_before)
            loads += ref.mem_rmask != 0
            stores += ref.mem_wmask != 0
            last_pc = ref.pc
            retired += 1
        elif int(dut.ret_trap.value):
            # The RTL says the oldest instruction traps. The reference model
            # must agree, on the same instruction and with the same cause.
            try:
                ref = iss.step()
                raise AssertionError(
                    f"cycle {cycle}: RTL trapped at pc=0x{int(dut.ret_pc.value):08x} "
                    f"but the reference model retired {ref.mnemonic} at pc=0x{ref.pc:08x}")
            except Trap as t:
                assert t.pc == int(dut.ret_pc.value), \
                    f"trap pc mismatch: RTL=0x{int(dut.ret_pc.value):08x} REF=0x{t.pc:08x}"
                trap_seen = t.cause
                last_pc = t.pc
                cov.sample_trap(t.cause)
        # else: a pipeline bubble, nothing retires this cycle
        await FallingEdge(dut.clk)
    else:
        raise AssertionError(f"no halt within {max_cycles} cycles")
    cycles = cycle

    # Run a few more cycles after the halt: the core must stay halted, keep
    # its PC, and retire nothing. This also gives the SVA properties clock
    # edges to check the halted state.
    halt_pc = int(dut.dbg_pc.value)

    # Fetch must stop with the instruction that halted the core. The pipeline
    # has already fetched past it by the time it reaches EX, so the PC may be
    # up to 8 bytes ahead, but no further.
    assert 0 <= halt_pc - last_pc <= 8, \
        f"core kept fetching after the halt: PC=0x{halt_pc:08x}, last instruction at 0x{last_pc:08x}"

    for _ in range(8):
        await FallingEdge(dut.clk)
        await ReadOnly()
        assert int(dut.halted.value), "core left the halted state without reset"
        assert not int(dut.ret_valid.value), "core retired an instruction while halted"
        assert int(dut.dbg_pc.value) == halt_pc, "PC changed while halted"

    # Final status checks.
    rtl_trapped = int(dut.trapped.value)
    rtl_cause = int(dut.trap_cause.value)
    if trap_seen is not None:
        assert rtl_trapped and rtl_cause == trap_seen, \
            f"trap mismatch: RTL trapped={rtl_trapped} cause={rtl_cause}, REF cause={trap_seen}"
    else:
        assert not rtl_trapped, f"RTL trapped (cause {rtl_cause}) but the reference model halted normally"
        assert iss.halted, "RTL halted but the reference model did not"

    assert bytes(console) == bytes(iss.console), \
        f"console mismatch: RTL={bytes(console)!r} REF={bytes(iss.console)!r}"

    if expect == "pass":
        assert trap_seen is None, f"unexpected trap, cause {trap_seen}"
        a0 = iss.regs[10]
        assert a0 == 0, f"program reported failure: a0={a0} (number of the failed CHECK)"
    elif expect == "halt":
        assert trap_seen is None, f"unexpected trap, cause {trap_seen}"
    elif expect.startswith("trap:"):
        want = int(expect.split(":")[1])
        assert trap_seen == want, f"expected trap cause {want}, got {trap_seen}"

    want_console = os.environ.get("CF_CONSOLE")
    if want_console:
        assert want_console in console.decode(errors="replace"), f"console was {console!r}"

    if os.environ.get("CF_COV_OUT"):
        cov.save(os.environ["CF_COV_OUT"])

    # `cycles` counts clock cycles from reset release up to and including
    # the cycle in which the last instruction retired.
    stats = {"retired": retired, "cycles": cycles, "load_use_stalls": stalls,
             "redirect_flushes": flushes, "loads": loads, "stores": stores}
    if os.environ.get("CF_STATS_OUT"):
        Path(os.environ["CF_STATS_OUT"]).write_text(json.dumps(stats))
    dut._log.info("retired %d instructions in %d cycles (CPI %.3f), %d load-use stalls, "
                  "%d redirects, console=%r", retired, cycles, cycles / max(retired, 1),
                  stalls, flushes, console.decode(errors="replace"))
