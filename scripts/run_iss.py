#!/usr/bin/env python3
"""Run a program on the Python reference model alone and print a trace.

Usage: run_iss.py <program.hex> [--quiet]
Handy for working out what the RTL *should* do before opening a waveform.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "reference_model"))
from rv32i_iss import RV32ISS, Trap  # noqa: E402

ABI = ["zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "s0", "s1", "a0", "a1", "a2", "a3",
       "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11",
       "t3", "t4", "t5", "t6"]


def main() -> None:
    iss = RV32ISS()
    iss.load_hex(sys.argv[1])
    quiet = "--quiet" in sys.argv
    try:
        while not iss.halted and iss.instret < 1_000_000:
            r = iss.step()
            if not quiet:
                wr = f"{ABI[r.rd]}=0x{r.rd_wdata:08x}" if r.rd else ""
                mem = ""
                if r.mem_wmask:
                    mem = f"store [0x{r.mem_addr:08x}] mask={r.mem_wmask:04b}"
                elif r.mem_rmask:
                    mem = f"load  [0x{r.mem_addr:08x}]"
                print(f"{r.pc:08x}  {r.insn:08x}  {r.mnemonic:<6} {wr:<20} {mem}")
    except Trap as t:
        print(f"TRAP cause={t.cause} at pc=0x{t.pc:08x} insn=0x{t.insn:08x}")
    print(f"retired={iss.instret} a0={iss.regs[10]} console={bytes(iss.console)!r}")


if __name__ == "__main__":
    main()
