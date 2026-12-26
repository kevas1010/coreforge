#!/usr/bin/env python3
"""Check that the testbench can fail.

Applies one deliberate bug ("mutant") at a time to the RTL, runs a short
regression, and reports whether the tests caught it. A mutant that survives
means the tests have a blind spot. The original file is always restored.

Shared-module mutants affect both cores; core-specific mutants are only
caught by that core's runs. The regression runs both cores every time, with
5 random seeds per core to keep it quick.

Usage: python3 scripts/mutation_smoke.py [-k <pytest filter>] [--only <name>[,<name>...]]
"""
import argparse
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

DEFAULT = "test_directed or c_sort or test_trap or test_random"
LATENCY = "test_latency"    # for bugs that only show when memory makes the core wait
ICACHE = "test_icache_unit"
DCACHE = "test_dcache_unit"

# (name, file, old text, new text[, pytest filter])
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

    # ---- pipelined core (milestone 2) ----
    ("pipe_no_exmem_fwd_rs1", "rtl/core/cf_core_pipe.sv",
     "assign fwd_exmem_rs1 = ex_mem.valid", "assign fwd_exmem_rs1 = 1'b0 && ex_mem.valid"),
    ("pipe_no_exmem_fwd_rs2", "rtl/core/cf_core_pipe.sv",
     "assign fwd_exmem_rs2 = ex_mem.valid", "assign fwd_exmem_rs2 = 1'b0 && ex_mem.valid"),
    ("pipe_no_memwb_fwd_rs1", "rtl/core/cf_core_pipe.sv",
     "assign fwd_memwb_rs1 = rf_we &&", "assign fwd_memwb_rs1 = 1'b0 && rf_we &&"),
    ("pipe_no_memwb_fwd_rs2", "rtl/core/cf_core_pipe.sv",
     "assign fwd_memwb_rs2 = rf_we &&", "assign fwd_memwb_rs2 = 1'b0 && rf_we &&"),
    ("pipe_fwd_priority_swapped", "rtl/core/cf_core_pipe.sv",
     "    if (fwd_exmem_rs1)      ex_rs1 = exmem_result;\n    else if (fwd_memwb_rs1) ex_rs1 = wb_value;",
     "    if (fwd_memwb_rs1)      ex_rs1 = wb_value;\n    else if (fwd_exmem_rs1) ex_rs1 = exmem_result;"),
    ("pipe_fwd_from_x0", "rtl/core/cf_core_pipe.sv",
     "ex_mem.reg_write && (ex_mem.rd != 5'd0) && (ex_mem.rd == id_ex.rs1)",
     "ex_mem.reg_write && (ex_mem.rd == id_ex.rs1)"),
    ("pipe_no_wb_id_bypass", "rtl/core/cf_core_pipe.sv",
     "assign id_rs1_val = (rf_we && mem_wb.rd == id_rs1) ? wb_value : rf_rdata1;",
     "assign id_rs1_val = rf_rdata1;"),
    ("pipe_no_load_use_stall", "rtl/core/cf_core_pipe.sv",
     "assign stall = id_ex.valid && id_ex.mem_read", "assign stall = 1'b0 && id_ex.valid && id_ex.mem_read"),
    ("pipe_stall_ignores_rs2", "rtl/core/cf_core_pipe.sv",
     "|| (id_uses_rs2 && id_rs2 == id_ex.rd))", "|| 1'b0)"),
    ("pipe_no_flush_on_redirect", "rtl/core/cf_core_pipe.sv",
     "assign flush = ex_redirect || ex_stop;", "assign flush = ex_stop;"),
    ("pipe_flush_keeps_id_ex", "rtl/core/cf_core_pipe.sv",
     "      if (flush || stall) begin", "      if (stall) begin"),
    ("pipe_no_fetch_stop", "rtl/core/cf_core_pipe.sv",
     "        fetch_stop  <= 1'b1;", "        fetch_stop  <= 1'b0;"),
    # Two independent gates stop a trapping store; removing only one is an
    # equivalent mutant, so this one removes both.
    ("pipe_store_on_trap", "rtl/core/cf_core_pipe.sv",
     ["ex_mem.mem_write  <= id_ex.mem_write && !ex_trap;",
      "assign mem_active = ex_mem.valid && !ex_mem.trap && !halted && !rst;"],
     ["ex_mem.mem_write  <= id_ex.mem_write;",
      "assign mem_active = ex_mem.valid && !halted && !rst;"]),
    ("pipe_branch_target_wrong_pc", "rtl/core/cf_core_pipe.sv",
     "(id_ex.pc + id_ex.imm)", "(if_id.pc + id_ex.imm)"),

    # ---- waiting for memory ----
    ("mem_pc_moves_in_if_wait", "rtl/core/cf_core_pipe.sv",
     "        if_id.valid        <= 1'b0;\n",
     "        if_id.valid        <= 1'b0;\n        pc <= pc + 32'd4;\n", LATENCY),
    ("mem_stale_fetch_accepted", "rtl/core/cf_core_pipe.sv",
     "ibuf_valid || (imem_resp_valid && !if_kill);", "ibuf_valid || imem_resp_valid;", LATENCY),
    ("mem_kill_drops_request_addr", "rtl/core/cf_core_pipe.sv",
     "assign imem_req_addr  = if_kill ? if_kill_addr : pc;", "assign imem_req_addr  = pc;", LATENCY),
    ("mem_fetch_after_stop", "rtl/core/cf_core_pipe.sv",
     " && (if_kill || !fetch_stop);", ";", LATENCY),
    ("mem_wb_not_bubbled", "rtl/core/cf_core_pipe.sv",
     "      mem_wb.valid <= 1'b0;\n      // The producer", "      // The producer", LATENCY),
    ("mem_retire_on_accept", "rtl/core/cf_core_pipe.sv",
     "assign mem_wait   = mem_access && !dmem_resp_valid;",
     "assign mem_wait   = dmem_req_valid && !dmem_req_ready;", LATENCY),
    ("mem_store_sent_twice", "rtl/core/cf_core_pipe.sv",
     "else if (dmem_req_valid && dmem_req_ready) mem_sent <= 1'b1;",
     "else if (dmem_req_valid && dmem_req_ready) mem_sent <= !dmem_req_we;", LATENCY),
    ("mem_frozen_ex_loses_fwd_rs1", "rtl/core/cf_core_pipe.sv",
     "      if (fwd_memwb_rs1) id_ex.rs1_val <= wb_value;\n", "", LATENCY),
    ("mem_frozen_ex_loses_fwd_rs2", "rtl/core/cf_core_pipe.sv",
     "      if (fwd_memwb_rs2) id_ex.rs2_val <= wb_value;\n", "", LATENCY),
    ("mem_stall_double_counted", "rtl/core/cf_core_pipe.sv",
     "assign stall_load_use = stall && !flush && !halted && !mem_wait;",
     "assign stall_load_use = stall && !flush && !halted;", LATENCY),
    ("mem_fetch_ignores_ready", "rtl/core/cf_core_pipe.sv",
     "else if (imem_req_valid && imem_req_ready) if_sent <= 1'b1;",
     "else if (imem_req_valid) if_sent <= 1'b1;", LATENCY),
    ("mem_ex_mem_not_frozen", "rtl/core/cf_core_pipe.sv",
     "      if (fwd_memwb_rs2) id_ex.rs2_val <= wb_value;\n",
     "      if (fwd_memwb_rs2) id_ex.rs2_val <= wb_value;\n      ex_mem.valid <= id_ex.valid;\n", LATENCY),
    ("mem_ifid_moves_during_data_wait", "rtl/core/cf_core_pipe.sv",
     "      if (fwd_memwb_rs2) id_ex.rs2_val <= wb_value;\n",
     "      if (fwd_memwb_rs2) id_ex.rs2_val <= wb_value;\n"
     "      if (if_ready && !flush && !stall && !fetch_stop) begin\n"
     "        pc <= pc + 32'd4; if_id.valid <= 1'b1; if_id.pc <= pc; if_id.instr <= if_instr;\n"
     "      end\n", LATENCY),

    # ---- stall counters (caught by the cycle formula) ----
    ("cnt_fetch_bubble_counted_after_flush", "rtl/core/cf_core_pipe.sv",
     "assign stall_fetch    = if_id.fetch_bubble && !flush &&",
     "assign stall_fetch    = if_id.fetch_bubble &&", LATENCY),
    ("cnt_data_stall_misses_first_cycle", "rtl/core/cf_core_pipe.sv",
     "assign stall_data     = mem_wait;", "assign stall_data     = mem_wait && mem_sent;", LATENCY),

    # ---- instruction cache ----
    ("ic_index_from_wrong_bits", "rtl/mem/cf_icache.sv",
     ["assign {tag, idx, word} = req_addr[31:2];", "= {tag, idx, {(WW+2){1'b0}}};"],
     ["assign {idx, tag, word} = req_addr[31:2];", "= {idx, tag, {(WW+2){1'b0}}};"], ICACHE),
    ("ic_tag_drops_a_bit", "rtl/mem/cf_icache.sv",
     "(tags[idx] == tag)", "(tags[idx][TW-1:1] == tag[TW-1:1])", ICACHE),
    ("ic_valid_not_set", "rtl/mem/cf_icache.sv",
     "          valid[idx] <= 1'b1;\n", "", ICACHE),
    ("ic_wrong_word_in_line", "rtl/mem/cf_icache.sv",
     "assign resp_rdata = data[{idx, word}];", "assign resp_rdata = data[{idx, ~word}];", ICACHE),
    ("ic_refill_wrong_index", "rtl/mem/cf_icache.sv",
     "data[{idx, beat}] <= mem_resp_rdata;", "data[{~idx, beat}] <= mem_resp_rdata;", ICACHE),
    ("ic_valid_survives_reset", "rtl/mem/cf_icache.sv",
     "      valid     <= '0;\n", "", ICACHE),

    # ---- data cache ----
    ("dc_store_hit_leaves_line_stale", "rtl/mem/cf_dcache.sv",
     "if (resp_valid && req_we && hit) begin", "if (resp_valid && req_we && hit && !through) begin", DCACHE),
    ("dc_wrong_byte_mask", "rtl/mem/cf_dcache.sv",
     "if (req_be[b]) data", "if (req_be[3-b]) data", DCACHE),
    ("dc_writeback_to_new_address", "rtl/mem/cf_dcache.sv",
     "mem_req_addr = {tags[idx], idx,", "mem_req_addr = {tag, idx,", DCACHE),
    ("dc_dirty_never_cleared", "rtl/mem/cf_dcache.sv",
     "            dirty[idx] <= 1'b0;\n", "", DCACHE),
    ("dc_dirty_never_set", "rtl/mem/cf_dcache.sv",
     "        if (!through) dirty[idx] <= 1'b1;\n", "", DCACHE),

    # ---- arbiter and address decode ----
    ("arb_starves_fetch", "rtl/mem/cf_mem_arbiter.sv",
     "? owner_d : d_req_valid;", "? owner_d : 1'b1;", LATENCY),
    ("arb_swaps_waiting_request", "rtl/mem/cf_mem_arbiter.sv",
     "assign sel_d = (busy || locked) ?", "assign sel_d = busy ?", LATENCY),
    ("console_store_cached", "rtl/soc/cf_soc.sv",
     "assign sel_ram     = (dmem_addr < MEM_BYTES);",
     "assign sel_ram     = (dmem_addr < MEM_BYTES) || sel_console;", LATENCY),
]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("-k", help="pytest filter to use for every mutant")
    ap.add_argument("--only", help="run only these mutants (comma-separated names)")
    args = ap.parse_args()

    # A run that was killed mid-mutant leaves <file>.mutation_backup behind.
    # Restore any such file before doing anything else.
    for bak in ROOT.glob("rtl/**/*.mutation_backup"):
        bak.rename(bak.with_suffix(""))
        print(f"[restore] {bak.with_suffix('')} restored from an interrupted run")

    only = set(args.only.split(",")) if args.only else None
    survived = []
    for name, rel, old, new, *tests in MUTANTS:
        if only and name not in only:
            continue
        path = ROOT / rel
        original = path.read_text()
        olds = old if isinstance(old, list) else [old]
        news = new if isinstance(new, list) else [new]
        if any(original.count(o) != 1 for o in olds):
            print(f"[skip] {name}: pattern not found exactly once in {rel}")
            continue
        mutated = original
        for o, n in zip(olds, news):
            mutated = mutated.replace(o, n)
        backup = path.with_name(path.name + ".mutation_backup")
        backup.write_text(original)
        try:
            path.write_text(mutated)
            # Force a rebuild for this mutant.
            subprocess.run(["rm", "-rf", str(ROOT / "build" / "verilator_soc")], check=True)
            res = subprocess.run(
                [sys.executable, "-m", "pytest", "-q", "-x", "-p", "no:cacheprovider",
                 str(ROOT / "verification" / "cocotb" / "test_core.py"), "-k",
                 args.k or (tests[0] if tests else DEFAULT)],
                capture_output=True, text=True,
                env={**os.environ, "CF_RANDOM_SEEDS": "5"})
            caught = res.returncode != 0
            summary = [l for l in res.stdout.splitlines() if l.startswith("FAILED")][:1]
            print(f"[{'caught' if caught else 'SURVIVED'}] {name}  {summary[0] if summary else ''}")
            if not caught:
                survived.append(name)
        finally:
            path.write_text(original)
            backup.unlink()
    subprocess.run(["rm", "-rf", str(ROOT / "build" / "verilator_soc")], check=True)
    print(f"\n{len(survived)} mutant(s) survived: {survived}" if survived else "\nall mutants caught")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())
