// -----------------------------------------------------------------------------
// CoreForge: SystemVerilog assertions for the five-stage pipelined core
//
// Bound into cf_core_pipe with `bind`. The first group repeats the
// single-cycle invariants; the second group checks the hazard logic.
// The installed simulator (Verilator 5.020) lacks `default disable iff`, so
// each property repeats `disable iff (rst)`.
// -----------------------------------------------------------------------------
module cf_core_pipe_sva (
  input logic        clk,
  input logic        rst,
  input logic [31:0] pc,
  input logic        halted,
  input logic        trapped,
  input logic        fetch_stop,
  input logic        stall,
  input logic        flush,
  input logic        ex_stop,
  input logic        rf_we,
  input logic        dmem_re,
  input logic        dmem_we,
  input logic [3:0]  dmem_be,
  input logic        if_id_valid,
  input logic        id_ex_valid,
  input logic        id_ex_uses_rs1,
  input logic        id_ex_uses_rs2,
  input logic        ex_mem_mem_read,
  input logic        fwd_exmem_rs1,
  input logic        fwd_exmem_rs2,
  input logic        ret_valid,
  input logic        ret_trap
);

  default clocking cb @(posedge clk); endclocking

  // ---- invariants shared with the single-cycle core ----
  a_pc_aligned:            assert property (disable iff (rst) pc[1:0] == 2'b00);
  a_halt_sticky:           assert property (disable iff (rst) halted |=> halted);
  a_trap_implies_halt:     assert property (disable iff (rst) trapped |-> halted);
  a_pc_frozen_when_halted: assert property (disable iff (rst) halted |=> $stable(pc));
  a_no_write_when_halted:  assert property (disable iff (rst) halted |-> !(rf_we || dmem_we || dmem_re));
  a_re_we_exclusive:       assert property (disable iff (rst) !(dmem_re && dmem_we));
  a_store_has_lanes:       assert property (disable iff (rst) dmem_we |-> (dmem_be != 4'b0000));
  a_ret_one_kind:          assert property (disable iff (rst) !(ret_valid && ret_trap));

  // ---- hazard logic ----
  // A load-use stall holds the PC for one cycle and puts a bubble in EX.
  a_stall_holds_pc: assert property (disable iff (rst)
    (stall && !flush && !halted) |=> $stable(pc));
  a_stall_bubble:   assert property (disable iff (rst)
    (stall && !flush && !halted) |=> !id_ex_valid);

  // A load-use stall lasts exactly one cycle: the load has moved on to MEM.
  a_stall_one_cycle: assert property (disable iff (rst)
    (stall && !flush && !halted) |=> !stall);

  // A flush leaves no valid instruction in IF/ID or ID/EX.
  a_flush_clears: assert property (disable iff (rst)
    (flush && !halted) |=> (!if_id_valid && !id_ex_valid));

  // A load result is never forwarded from EX/MEM (it is not ready there).
  a_no_load_fwd_rs1: assert property (disable iff (rst)
    (id_ex_valid && id_ex_uses_rs1 && fwd_exmem_rs1) |-> !ex_mem_mem_read);
  a_no_load_fwd_rs2: assert property (disable iff (rst)
    (id_ex_valid && id_ex_uses_rs2 && fwd_exmem_rs2) |-> !ex_mem_mem_read);

  // Once a halting or trapping instruction is in EX, fetch stops for good.
  a_stop_fetch: assert property (disable iff (rst)
    (ex_stop && !halted) |=> fetch_stop);
  a_no_fetch_after_stop: assert property (disable iff (rst)
    fetch_stop |=> !if_id_valid);

  // After the stop, nothing new enters EX: everything younger than the
  // halting instruction was flushed.
  a_no_new_work_after_stop: assert property (disable iff (rst)
    (fetch_stop && !ex_stop) |-> !id_ex_valid);

endmodule

bind cf_core_pipe cf_core_pipe_sva u_sva (
  .clk, .rst, .pc, .halted, .trapped, .fetch_stop, .stall, .flush, .ex_stop,
  .rf_we, .dmem_re, .dmem_we, .dmem_be,
  .if_id_valid    (if_id.valid),
  .id_ex_valid    (id_ex.valid),
  .id_ex_uses_rs1 (id_ex.uses_rs1),
  .id_ex_uses_rs2 (id_ex.uses_rs2),
  .ex_mem_mem_read(ex_mem.mem_read),
  .fwd_exmem_rs1, .fwd_exmem_rs2,
  .ret_valid, .ret_trap
);
