// -----------------------------------------------------------------------------
// CoreForge: SystemVerilog assertions for the five-stage pipelined core
//
// Bound into cf_core_pipe with `bind`. The first group repeats the
// single-cycle invariants, the second checks the hazard logic and the third
// checks the memory handshake.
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
  input logic        stall_load_use,
  input logic        stall_fetch,
  input logic        stall_mem,
  input logic        imem_req_valid,
  input logic        imem_req_ready,
  input logic [31:0] imem_addr,
  input logic        imem_resp_valid,
  input logic        imem_resp_ready,
  input logic        dmem_req_valid,
  input logic        dmem_req_ready,
  input logic [31:0] dmem_addr,
  input logic        dmem_we,
  input logic [3:0]  dmem_be,
  input logic [31:0] dmem_wdata,
  input logic        dmem_resp_valid,
  input logic        dmem_resp_ready,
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
  a_store_has_lanes:       assert property (disable iff (rst) (dmem_req_valid && dmem_we) |-> (dmem_be != 4'b0000));
  a_ret_one_kind:          assert property (disable iff (rst) !(ret_valid && ret_trap));

  // ---- hazard logic ----
  // The hazard rules below apply on cycles where the pipeline moves. While
  // MEM waits for memory, everything above WB is frozen instead.
  // A load-use stall holds the PC for one cycle and puts a bubble in EX.
  a_stall_holds_pc: assert property (disable iff (rst)
    (stall && !flush && !halted && !mem_wait) |=> $stable(pc));
  a_stall_bubble:   assert property (disable iff (rst)
    (stall && !flush && !halted && !mem_wait) |=> !id_ex_valid);

  // A load-use stall lasts one moving cycle: the load then moves on to MEM.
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
  // A request that is waiting for ready stays up, and its fields don't move.
  a_ireq_stable: assert property (disable iff (rst)
    (imem_req_valid && !imem_req_ready) |=> (imem_req_valid && $stable(imem_addr)));
  a_dreq_stable: assert property (disable iff (rst)
    (dmem_req_valid && !dmem_req_ready) |=>
      (dmem_req_valid && $stable(dmem_addr) && $stable(dmem_we) &&
       $stable(dmem_be) && $stable(dmem_wdata)));

  // At most one request outstanding per port: count accepted requests whose
  // response has not been taken yet.
  logic [1:0] i_out, d_out;
  logic       i_acc, i_tak, d_acc, d_tak;
  assign i_acc = imem_req_valid && imem_req_ready;
  assign i_tak = imem_resp_valid && imem_resp_ready;
  assign d_acc = dmem_req_valid && dmem_req_ready;
  assign d_tak = dmem_resp_valid && dmem_resp_ready;
  always_ff @(posedge clk) begin
    if (rst) begin
      i_out <= 2'd0;
      d_out <= 2'd0;
    end else begin
      i_out <= i_out + {1'b0, i_acc} - {1'b0, i_tak};
      d_out <= d_out + {1'b0, d_acc} - {1'b0, d_tak};
    end
  end
  a_i_one_outstanding: assert property (disable iff (rst) i_out <= 2'd1);
  a_d_one_outstanding: assert property (disable iff (rst) d_out <= 2'd1);
  // No new request while one is outstanding (so each store goes out once).
  a_i_no_second_req: assert property (disable iff (rst) (i_out != 2'd0) |-> !i_acc);
  a_d_no_second_req: assert property (disable iff (rst) (d_out != 2'd0) |-> !d_acc);
  // A response only comes for a request that was accepted.
  a_i_resp_has_req: assert property (disable iff (rst) i_tak |-> (i_acc || i_out != 2'd0));
  a_d_resp_has_req: assert property (disable iff (rst) d_tak |-> (d_acc || d_out != 2'd0));

  // While MEM waits, nothing reaches WB: no retirement and no register write
  // in the next cycle.
  a_wait_bubble: assert property (disable iff (rst)
    (mem_wait && !halted) |=> (!ret_valid && !ret_trap && !rf_we));
  // Waiting freezes the PC.
  a_wait_holds_pc: assert property (disable iff (rst)
    (mem_wait && !halted) |=> $stable(pc));

  // ---- stall counters ----
  // A lost cycle has one cause, so at most one stall counter counts it.
  a_one_stall_cause: assert property (disable iff (rst)
    $onehot0({stall_load_use, stall_fetch, stall_mem}));

endmodule

bind cf_core_pipe cf_core_pipe_sva u_sva (
  .clk, .rst, .pc, .halted, .trapped, .fetch_stop, .stall, .flush, .ex_stop,
  .rf_we, .mem_wait, .stall_load_use, .stall_fetch, .stall_mem,
  .imem_req_valid, .imem_req_ready, .imem_addr, .imem_resp_valid, .imem_resp_ready,
  .dmem_req_valid, .dmem_req_ready, .dmem_addr, .dmem_we, .dmem_be, .dmem_wdata,
  .dmem_resp_valid, .dmem_resp_ready,
  .if_id_valid    (if_id.valid),
  .id_ex_valid    (id_ex.valid),
  .id_ex_uses_rs1 (id_ex.uses_rs1),
  .id_ex_uses_rs2 (id_ex.uses_rs2),
  .ex_mem_mem_read(ex_mem.mem_read),
  .fwd_exmem_rs1, .fwd_exmem_rs2,
  .ret_valid, .ret_trap
);
