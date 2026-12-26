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
  input logic        mem_wait,
  input logic        if_kill,
  input logic        stall_load_use,
  input logic        stall_fetch,
  input logic        stall_data,
  input logic        imem_req_valid,
  input logic        imem_req_ready,
  input logic [31:0] imem_req_addr,
  input logic        imem_resp_valid,
  input logic        dmem_req_valid,
  input logic        dmem_req_ready,
  input logic [31:0] dmem_req_addr,
  input logic        dmem_req_we,
  input logic [3:0]  dmem_req_be,
  input logic [31:0] dmem_req_wdata,
  input logic        dmem_resp_valid,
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
  a_no_write_when_halted:  assert property (disable iff (rst) halted |-> !(rf_we || dmem_req_valid));
  a_store_has_lanes:       assert property (disable iff (rst) (dmem_req_valid && dmem_req_we) |-> (dmem_req_be != 4'b0000));
  a_ret_one_kind:          assert property (disable iff (rst) !(ret_valid && ret_trap));

  // ---- hazard logic ----
  // A load-use stall holds the PC for one cycle and puts a bubble in EX.
  a_stall_holds_pc: assert property (disable iff (rst)
    (stall && !flush && !halted) |=> $stable(pc));
  a_stall_bubble:   assert property (disable iff (rst)
    (stall && !flush && !halted && !mem_wait) |=> !id_ex_valid);

  // A load-use stall lasts exactly one cycle once the pipe moves: the load has
  // gone on to MEM.
  a_stall_one_cycle: assert property (disable iff (rst)
    (stall && !flush && !halted && !mem_wait) |=> !stall);

  // A flush leaves no valid instruction in IF/ID or ID/EX.
  a_flush_clears: assert property (disable iff (rst)
    (flush && !halted && !mem_wait) |=> (!if_id_valid && !id_ex_valid));

  // A load result is never forwarded from EX/MEM (it is not ready there).
  a_no_load_fwd_rs1: assert property (disable iff (rst)
    (id_ex_valid && id_ex_uses_rs1 && fwd_exmem_rs1) |-> !ex_mem_mem_read);
  a_no_load_fwd_rs2: assert property (disable iff (rst)
    (id_ex_valid && id_ex_uses_rs2 && fwd_exmem_rs2) |-> !ex_mem_mem_read);

  // Once a halting or trapping instruction is in EX, fetch stops for good.
  a_stop_fetch: assert property (disable iff (rst)
    (ex_stop && !halted && !mem_wait) |=> fetch_stop);
  a_no_fetch_after_stop: assert property (disable iff (rst)
    fetch_stop |=> !if_id_valid);

  // After the stop, nothing new enters EX: everything younger than the
  // halting instruction was flushed.
  a_no_new_work_after_stop: assert property (disable iff (rst)
    (fetch_stop && !ex_stop) |-> !id_ex_valid);

  // ---- memory handshake ----
  // Requests accepted but not answered, tracked here rather than taken from
  // the core's own flags.
  logic i_out, d_out, store_done;
  always_ff @(posedge clk) begin
    if (rst) begin
      i_out <= 1'b0; d_out <= 1'b0; store_done <= 1'b0;
    end else begin
      i_out <= (i_out || (imem_req_valid && imem_req_ready)) && !imem_resp_valid;
      d_out <= (d_out || (dmem_req_valid && dmem_req_ready)) && !dmem_resp_valid;
      store_done <= mem_wait && (store_done || (dmem_req_valid && dmem_req_ready && dmem_req_we));
    end
  end

  // A request holds still until it is accepted.
  a_ireq_stable: assert property (disable iff (rst)
    (imem_req_valid && !imem_req_ready) |=> (imem_req_valid && $stable(imem_req_addr)));
  a_dreq_stable: assert property (disable iff (rst)
    (dmem_req_valid && !dmem_req_ready) |=> (dmem_req_valid &&
      $stable({dmem_req_addr, dmem_req_we, dmem_req_be, dmem_req_wdata})));

  a_ireq_one_outstanding: assert property (disable iff (rst) i_out |-> !imem_req_valid);
  a_dreq_one_outstanding: assert property (disable iff (rst) d_out |-> !dmem_req_valid);

  // One store instruction in MEM sends one request.
  a_store_once: assert property (disable iff (rst)
    store_done |-> !(dmem_req_valid && dmem_req_ready));

  // While MEM waits, everything above it holds and WB only sees bubbles.
  a_mem_wait_holds_pc: assert property (disable iff (rst) mem_wait |=> $stable(pc));
  a_mem_wait_no_commit: assert property (disable iff (rst)
    mem_wait |=> !(ret_valid || ret_trap || rf_we));

  // The PC waits for the instruction it points at.
  a_if_wait_holds_pc: assert property (disable iff (rst)
    ((imem_req_valid || i_out) && !imem_resp_valid && !flush) |=> $stable(pc));

  // After the stop the only fetch left is one that was already under way.
  a_no_new_fetch_after_stop: assert property (disable iff (rst)
    (fetch_stop && imem_req_valid) |-> if_kill);

  // A lost cycle has one cause, so at most one stall output is high.
  a_one_stall_cause: assert property (disable iff (rst)
    $onehot0({stall_load_use, stall_fetch, stall_data}));

endmodule

bind cf_core_pipe cf_core_pipe_sva u_sva (
  .clk, .rst, .pc, .halted, .trapped, .fetch_stop, .stall, .flush, .ex_stop,
  .rf_we, .mem_wait, .if_kill, .stall_load_use, .stall_fetch, .stall_data,
  .imem_req_valid, .imem_req_ready, .imem_req_addr, .imem_resp_valid,
  .dmem_req_valid, .dmem_req_ready, .dmem_req_addr, .dmem_req_we, .dmem_req_be,
  .dmem_req_wdata, .dmem_resp_valid,
  .if_id_valid    (if_id.valid),
  .id_ex_valid    (id_ex.valid),
  .id_ex_uses_rs1 (id_ex.uses_rs1),
  .id_ex_uses_rs2 (id_ex.uses_rs2),
  .ex_mem_mem_read(ex_mem.mem_read),
  .fwd_exmem_rs1, .fwd_exmem_rs2,
  .ret_valid, .ret_trap
);
