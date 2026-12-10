// -----------------------------------------------------------------------------
// CoreForge: SystemVerilog assertions for the single-cycle core
//
// Bound into cf_core_sc with `bind` so the RTL file stays clean and synthesis
// never sees these. Each property states one rule the design must never break.
// If one fails, Verilator prints the assertion name and the simulation fails.
// -----------------------------------------------------------------------------
module cf_core_sc_sva (
  input logic        clk,
  input logic        rst,
  input logic [31:0] pc,
  input logic        halted,
  input logic        trapped,
  input logic        trap_now,
  input logic        dmem_re,
  input logic        dmem_we,
  input logic [3:0]  dmem_be,
  input logic        rf_we,
  input logic        ret_valid,
  input logic [4:0]  ret_rd,
  input logic [31:0] ret_rd_wdata,
  input logic [31:0] rs1_val,
  input logic [31:0] rs2_val,
  input logic [4:0]  rs1_addr,
  input logic [4:0]  rs2_addr
);

  default clocking cb @(posedge clk); endclocking
  // The installed simulator (Verilator 5.020) lacks `default disable iff`, so each
  // property repeats `disable iff (rst)`.

  // Without the C extension every PC must be 4-byte aligned.
  a_pc_aligned: assert property (disable iff (rst) pc[1:0] == 2'b00);

  // Once halted, the core stays halted until reset.
  a_halt_sticky: assert property (disable iff (rst) halted |=> halted);

  // A trapped core is always halted.
  a_trap_implies_halt: assert property (disable iff (rst) trapped |-> halted);

  // The PC must not move while halted.
  a_pc_frozen_when_halted: assert property (disable iff (rst) halted |=> $stable(pc));

  // A halted core makes no state changes.
  a_no_write_when_halted: assert property (disable iff (rst) halted |-> !(rf_we || dmem_we || dmem_re));

  // A trapping instruction must not change any state.
  a_no_write_on_trap: assert property (disable iff (rst) trap_now |-> !(rf_we || dmem_we || dmem_re));

  // Loads and stores are mutually exclusive.
  a_re_we_exclusive: assert property (disable iff (rst) !(dmem_re && dmem_we));

  // A store must enable at least one byte lane.
  a_store_has_lanes: assert property (disable iff (rst) dmem_we |-> (dmem_be != 4'b0000));

  // x0 always reads as zero.
  a_x0_reads_zero_1: assert property (disable iff (rst) (rs1_addr == 5'd0) |-> (rs1_val == 32'd0));
  a_x0_reads_zero_2: assert property (disable iff (rst) (rs2_addr == 5'd0) |-> (rs2_val == 32'd0));

  // The trace never reports a write to x0.
  a_trace_no_x0: assert property (disable iff (rst) (ret_rd == 5'd0) |-> (ret_rd_wdata == 32'd0));

  // Something retires every cycle unless halted or trapping.
  a_progress: assert property (disable iff (rst) !halted && !trap_now |-> ret_valid);

endmodule

bind cf_core_sc cf_core_sc_sva u_sva (
  .clk, .rst, .pc, .halted, .trapped, .trap_now,
  .dmem_re, .dmem_we, .dmem_be, .rf_we,
  .ret_valid, .ret_rd, .ret_rd_wdata,
  .rs1_val, .rs2_val, .rs1_addr, .rs2_addr
);
