#!/usr/bin/env python3
"""Check that the testbench can fail.

Applies one deliberate bug ("mutant") at a time to the RTL, runs a short
regression, and reports whether the tests caught it. A mutant that survives
means the tests have a blind spot. The original file is always restored.

Usage: python3 scripts/mutation_smoke.py [-k <pytest filter>]
"""
import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

MUTANTS = [
    ("sra_as_srl", "rtl/core/cf_alu.sv",
     "ALU_SRA:  y = $unsigned($signed(a) >>> shamt);", "ALU_SRA:  y = a >> shamt;"),
    ("slt_unsigned", "rtl/core/cf_alu.sv",
     "ALU_SLT:  y = {31'b0, $signed(a) < $signed(b)};", "ALU_SLT:  y = {31'b0, a < b};"),
    ("shamt_6_bits", "rtl/core/cf_alu.sv",
     "assign shamt = b[4:0];", "assign shamt = b[4:0] | {4'b0, b[5]};"),
    ("bge_strict", "rtl/core/cf_branch_unit.sv",
     "taken = ($signed(rs1) >= $signed(rs2));", "taken = ($signed(rs1) >  $signed(rs2));"),
    ("jalr_keeps_lsb", "rtl/core/cf_core_sc.sv",
     "{alu_y[31:1], 1'b0}", "alu_y"),
    ("lh_zero_extends", "rtl/core/cf_lsu.sv",
     "3'b001:  load_data = {{16{half_sel[15]}}, half_sel};", "3'b001:  load_data = {16'b0, half_sel};"),
    ("sb_wrong_lane", "rtl/core/cf_lsu.sv",
     "byte_en   = 4'b0001 << off;", "byte_en   = 4'b0001;"),
    ("x0_read_not_zero", "rtl/core/cf_regfile.sv",
     "assign rdata1 = (raddr1 == 5'd0) ? 32'b0 : regs[raddr1];",
     "assign rdata1 = (raddr1 == 5'd0) ? 32'hFFFF_FFFF : regs[raddr1];"),
    ("rf_write_on_store", "rtl/core/cf_core_sc.sv",
     "assign rf_we = commit && reg_write;", "assign rf_we = commit && (reg_write || mem_write);"),
    ("imm_b_bit11", "rtl/core/cf_imm_gen.sv",
     "IMM_B:   imm = {{20{instr[31]}}, instr[7],", "IMM_B:   imm = {{20{instr[31]}}, 1'b0,"),
    ("sub_ignored_in_op_imm", "rtl/core/cf_decoder.sv",
     "alu_op    = f3_to_alu(funct3, (funct3 == 3'b101) && instr[30]);",
     "alu_op    = f3_to_alu(funct3, instr[30]);"),
    ("csr_not_illegal", "rtl/core/cf_decoder.sv",
     "else                             illegal   = 1'b1;", "else                             illegal   = 1'b0;"),
    ("halt_not_sticky", "rtl/core/cf_core_sc.sv",
     "    end else if (!halted) begin", "    end else begin"),
]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("-k", default="directed or c_sort or trap or random_seed and (seed1 or seed2 or seed3)")
    ap.add_argument("--only", help="run a single mutant by name")
    args = ap.parse_args()

    survived = []
    for name, rel, old, new in MUTANTS:
        if args.only and name != args.only:
            continue
        path = ROOT / rel
        original = path.read_text()
        if original.count(old) != 1:
            print(f"[skip] {name}: pattern not found exactly once in {rel}")
            continue
        try:
            path.write_text(original.replace(old, new))
            # Force a rebuild for this mutant.
            subprocess.run(["rm", "-rf", str(ROOT / "build" / "verilator_soc")], check=True)
            res = subprocess.run(
                [sys.executable, "-m", "pytest", "-q", "-x", "-p", "no:cacheprovider",
                 str(ROOT / "verification" / "cocotb" / "test_core_sc.py"), "-k", args.k],
                capture_output=True, text=True)
            caught = res.returncode != 0
            summary = [l for l in res.stdout.splitlines() if l.startswith("FAILED")][:1]
            print(f"[{'caught' if caught else 'SURVIVED'}] {name}  {summary[0] if summary else ''}")
            if not caught:
                survived.append(name)
        finally:
            path.write_text(original)
    subprocess.run(["rm", "-rf", str(ROOT / "build" / "verilator_soc")], check=True)
    print(f"\n{len(survived)} mutant(s) survived: {survived}" if survived else "\nall mutants caught")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())
