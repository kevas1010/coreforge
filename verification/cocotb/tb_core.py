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
  CF_PIPELINED    "1" for the pipeline (default), "0" for the single-cycle core
  CF_MEM          what answers the pipeline's RAM requests:
                  "rtl:<n>"         cf_mem in the RTL, n cycles (default rtl:0)
                  "random:<first>:<count>"  Python model, random latency, one
                                    run of the program per seed
                  "dram:<n>"        Python model, fixed n cycles
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

import cocotb
from cocotb.triggers import ReadWrite, Timer

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "reference_model"), str(ROOT / "verification" / "lib")]

from coverage_model import Coverage  # noqa: E402
from dram_model import FixedDram, RandomMemory  # noqa: E402
from rv32i_iss import RV32ISS, Trap  # noqa: E402

FIELDS = [  # (RTL port, Retire attribute)
    ("ret_pc", "pc"), ("ret_insn", "insn"), ("ret_rd", "rd"),
    ("ret_rd_wdata", "rd_wdata"), ("ret_next_pc", "next_pc"),
    ("ret_mem_addr", "mem_addr"), ("ret_mem_rmask", "mem_rmask"),
    ("ret_mem_wmask", "mem_wmask"), ("ret_mem_wdata", "mem_wdata"),
]


COUNTERS = {  # stats.json key: RTL signal, high for one cycle per event
    "load_use_stalls": "stall_load_use", "redirect_flushes": "flush_redirect",
    "fetch_stall_cycles": "stall_fetch", "data_stall_cycles": "stall_data",
}


class Bench:
    """Clock and memory model. Driving the clock from here with immediate
    writes takes a third of the scheduler work of cocotb's Clock plus edge
    triggers, which matters when a program waits millions of cycles for DRAM."""

    def __init__(self, dut, ext=None):
        self.dut = dut
        self.ext = ext
        self.half = Timer(5, units="ns")

    async def reset(self):
        dut = self.dut
        dut.clk.setimmediatevalue(0)
        dut.rst.setimmediatevalue(1)
        await self.half
        for _ in range(3):
            dut.clk.setimmediatevalue(1)
            await self.half
            dut.clk.setimmediatevalue(0)
            await self.half
        dut.rst.setimmediatevalue(0)
        await ReadWrite()       # the first fetch request appears with rst low
        if self.ext:
            self.ext.drive()
        await self.half

    async def cycle(self):
        """One rising edge, then stop just before the next one, with all
        combinational logic settled. That is where the test samples."""
        self.dut.clk.setimmediatevalue(1)
        await self.half
        self.dut.clk.setimmediatevalue(0)
        if self.ext:
            self.ext.drive()
        await self.half


class ExternalMemory:
    """Connects a MemoryModel to the ext_* ports of cf_soc."""

    def __init__(self, dut, model):
        self.dut = dut
        self.model = model
        self.i_valid, self.i_addr = dut.ext_i_req_valid, dut.ext_i_req_addr
        self.d_valid = dut.ext_d_req_valid
        self.d_fields = [dut.ext_d_req_addr, dut.ext_d_req_we, dut.ext_d_req_be, dut.ext_d_req_wdata]
        self.answer_ports = [
            (dut.ext_i_req_ready, dut.ext_i_resp_valid, dut.ext_i_resp_rdata),
            (dut.ext_d_req_ready, dut.ext_d_resp_valid, dut.ext_d_resp_rdata)]
        self.driven = [None, None]

    def drive(self):
        """Called once per cycle, on the falling edge. Requests come straight
        from registers, so they do not depend on what is driven here."""
        i_req = self.i_addr.value.integer if self.i_valid.value.integer else None
        d_req = tuple(f.value.integer for f in self.d_fields) if self.d_valid.value.integer else None
        for port, answer in enumerate(self.model.step(i_req, d_req)):
            if answer != self.driven[port]:
                self.driven[port] = answer
                ready, rdata = answer
                req_ready, resp_valid, resp_rdata = self.answer_ports[port]
                req_ready.setimmediatevalue(int(ready))
                resp_valid.setimmediatevalue(int(rdata is not None))
                resp_rdata.setimmediatevalue(rdata or 0)

    def check_retired(self, ref):
        """A retired RAM access must have sent exactly one matching request."""
        if not (ref.mem_rmask or ref.mem_wmask) or ref.mem_addr >= len(self.model.mem):
            return
        want = (ref.mem_addr, int(ref.mem_wmask != 0), ref.mem_wmask)
        got = self.model.accepted_data.pop(0) if self.model.accepted_data else None
        assert got is not None and got[:3] == want and (not ref.mem_wmask or got[3] == ref.mem_wdata), \
            f"pc=0x{ref.pc:08x} ({ref.mnemonic}): memory saw request {got}, expected {want}"

    def check_end(self, iss):
        assert not self.model.accepted_data, \
            f"extra data requests: {self.model.accepted_data}"
        diff = [i for i, (a, b) in enumerate(zip(self.model.mem, iss.mem)) if a != b]
        assert not diff, f"final memory differs from the reference model, first at 0x{diff[0]:08x}"


@cocotb.test()
async def lockstep(dut):
    cov = Coverage()
    kind, *args = os.environ.get("CF_MEM", "rtl:0").split(":")
    if kind == "random":
        first, count = map(int, args)
        for seed in range(first, first + count):
            try:
                stats = await run_program(dut, cov, lambda image: RandomMemory(image, seed))
            except AssertionError as e:
                raise AssertionError(f"memory seed {seed}: {e}") from None
    elif kind == "dram":
        stats = await run_program(dut, cov, lambda image: FixedDram(image, int(args[0])))
    else:
        stats = await run_program(dut, cov)
        if int(args[0]) == 0:
            assert not (stats["fetch_stall_cycles"] or stats["data_stall_cycles"]), \
                f"memory stalls with zero-latency memory: {stats}"

    if os.environ.get("CF_COV_OUT"):
        cov.save(os.environ["CF_COV_OUT"])
    if os.environ.get("CF_STATS_OUT"):
        Path(os.environ["CF_STATS_OUT"]).write_text(json.dumps(stats))


async def run_program(dut, cov, make_model=None) -> dict:
    """Reset the core, run the program once in lock-step, return its counts."""
    expect = os.environ.get("CF_EXPECT", "pass")
    max_cycles = int(os.environ.get("CF_MAX_CYCLES", "200000"))

    iss = RV32ISS()
    iss.load_hex(os.environ["CF_HEX"])
    ext = ExternalMemory(dut, make_model(iss.mem)) if make_model else None
    console = bytearray()

    bench = Bench(dut, ext)
    await bench.reset()

    fields = [(port, getattr(dut, port), attr) for port, attr in FIELDS]
    counters = [(name, getattr(dut, port)) for name, port in COUNTERS.items()]
    counts = dict.fromkeys(COUNTERS, 0)
    retired = 0
    loads = 0
    stores = 0  # includes console stores
    trap_seen = None
    last_pc = 0  # PC of the newest instruction that retired or trapped
    for cycle in range(max_cycles):
        if dut.halted.value.integer:
            break

        if dut.console_valid.value.integer:
            console.append(dut.console_data.value.integer)
        for name, signal in counters:
            counts[name] += signal.value.integer

        if dut.ret_valid.value.integer:
            regs_before = list(iss.regs)
            try:
                ref = iss.step()
            except Trap as t:
                raise AssertionError(
                    f"cycle {cycle}: RTL retired pc=0x{int(dut.ret_pc.value):08x} "
                    f"but the reference model trapped (cause {t.cause})") from None
            for port, signal, attr in fields:
                got = signal.value.integer
                want = getattr(ref, attr)
                if got != want:
                    raise AssertionError(
                        f"cycle {cycle} pc=0x{ref.pc:08x} insn=0x{ref.insn:08x} "
                        f"({ref.mnemonic}): {port} RTL=0x{got:x} REF=0x{want:x}")
            if ext:
                ext.check_retired(ref)
            cov.sample(ref, regs_before)
            loads += ref.mem_rmask != 0
            stores += ref.mem_wmask != 0
            last_pc = ref.pc
            retired += 1
        elif dut.ret_trap.value.integer:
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
        await bench.cycle()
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

    fetches_at_halt = ext.model.accepted_fetches if ext else 0
    for _ in range(8):
        await bench.cycle()
        assert int(dut.halted.value), "core left the halted state without reset"
        assert not int(dut.ret_valid.value), "core retired an instruction while halted"
        assert int(dut.dbg_pc.value) == halt_pc, "PC changed while halted"

    # At most the fetch that was already under way may still go out.
    if ext:
        assert ext.model.accepted_fetches - fetches_at_halt <= 1, "core kept fetching after the halt"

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

    if ext:
        ext.check_end(iss)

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

    # `cycles` counts clock cycles from reset release up to and including
    # the cycle in which the last instruction retired. Every one of them is an
    # instruction, the pipeline fill, or a counted stall.
    if trap_seen is None:
        fill = 4 if os.environ.get("CF_PIPELINED", "1") == "1" else 0
        explained = (retired + fill + counts["load_use_stalls"] + 2 * counts["redirect_flushes"]
                     + counts["fetch_stall_cycles"] + counts["data_stall_cycles"])
        assert cycles == explained, f"{cycles} cycles, but the counters explain {explained}: {counts}"

    dut._log.info("retired %d instructions in %d cycles (CPI %.3f), %s, console=%r",
                  retired, cycles, cycles / max(retired, 1), counts,
                  console.decode(errors="replace"))
    return {"retired": retired, "cycles": cycles, "loads": loads, "stores": stores, **counts}
