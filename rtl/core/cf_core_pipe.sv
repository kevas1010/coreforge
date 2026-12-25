// -----------------------------------------------------------------------------
// CoreForge: five-stage pipelined RV32I core (milestone 2)
//
//   IF  : fetch at pc over a ready/valid port
//   ID  : decode, immediate, register read (with WB -> ID bypass)
//   EX  : forwarding muxes, ALU, branch compare, branch/jump resolution,
//         trap detection
//   MEM : data memory access over a ready/valid port
//   WB  : register write-back, retirement trace, halt
//
// Hazards:
//   * RAW on ALU results: forwarded from EX/MEM and MEM/WB into EX.
//   * Load-use: a one-cycle stall (bubble into EX), then MEM/WB forwarding.
//   * Same-cycle WB write and ID read: bypassed in ID.
//   * Control: branches and jumps resolve in EX. Fetch predicts not-taken
//     (falls through to pc + 4). A redirect flushes IF/ID and ID/EX, so a
//     taken branch or any jump costs 2 cycles.
//
// Traps and ECALL/EBREAK are detected in EX. The instruction moves on to WB,
// everything younger is flushed, and fetch stops. When it reaches WB the core
// halts (after retiring ECALL/EBREAK, or without retiring a trapping
// instruction). Older instructions in MEM and WB finish normally, which makes
// traps precise.
//
// Memory ports: a request is accepted when req_valid && req_ready, and holds
// still until then. The response comes in the same cycle or any later one.
// Each port has at most one request outstanding, and stores get a response too.
//
//   * IF waiting: if_id takes bubbles, the rest of the pipe keeps moving.
//   * MEM waiting: everything above WB freezes, WB takes bubbles. A fetch that
//     completes meanwhile waits in a one-entry buffer (ibuf).
//   * Redirect or halt with a fetch unfinished: that fetch runs to completion
//     and its response is dropped (if_kill). Only then is the target fetched.
//
// The ret_* and status ports match cf_core_sc, so the same testbench drives
// both cores.
// -----------------------------------------------------------------------------
module cf_core_pipe
  import cf_pkg::*;
#(
  parameter logic [31:0] RESET_PC = 32'h0000_0000
) (
  input  logic        clk,
  input  logic        rst,

  output logic        imem_req_valid,
  input  logic        imem_req_ready,
  output logic [31:0] imem_req_addr,
  input  logic        imem_resp_valid,
  input  logic [31:0] imem_resp_rdata,

  output logic        dmem_req_valid,
  input  logic        dmem_req_ready,
  output logic [31:0] dmem_req_addr,
  output logic        dmem_req_we,
  output logic [3:0]  dmem_req_be,
  output logic [31:0] dmem_req_wdata,
  input  logic        dmem_resp_valid,
  input  logic [31:0] dmem_resp_rdata,

  output logic        halted,
  output logic        trapped,
  output logic [3:0]  trap_cause,

  output logic        ret_valid,
  output logic        ret_trap,      // a trapping instruction reaches WB
  output logic [31:0] ret_pc,
  output logic [31:0] ret_insn,
  output logic [4:0]  ret_rd,
  output logic [31:0] ret_rd_wdata,
  output logic [31:0] ret_next_pc,
  output logic [31:0] ret_mem_addr,
  output logic [3:0]  ret_mem_rmask,
  output logic [3:0]  ret_mem_wmask,
  output logic [31:0] ret_mem_wdata,

  // performance / debug
  output logic [31:0] dbg_pc,
  output logic        stall_load_use,
  output logic        flush_redirect,
  output logic        stall_fetch,
  output logic        stall_data
);

  // ===========================================================================
  // Pipeline registers
  // ===========================================================================
  typedef struct packed {
    logic        valid;
    logic        fetch_bubble; // empty because the fetch had not returned
    logic [31:0] pc;
    logic [31:0] instr;
  } if_id_t;

  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] instr;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic [4:0]  rd;
    logic        uses_rs1;
    logic        uses_rs2;
    logic [31:0] rs1_val;
    logic [31:0] rs2_val;
    logic [31:0] imm;
    logic        reg_write;
    opa_sel_e    opa_sel;
    logic        opb_imm;
    alu_op_e     alu_op;
    wb_sel_e     wb_sel;
    logic        mem_read;
    logic        mem_write;
    logic        is_branch;
    logic        is_jal;
    logic        is_jalr;
    logic        is_halt;      // ECALL or EBREAK
    logic        illegal;
  } id_ex_t;

  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] instr;
    logic [4:0]  rd;
    logic        reg_write;
    wb_sel_e     wb_sel;
    logic        mem_read;
    logic        mem_write;
    logic [31:0] alu_y;        // result or effective address
    logic [31:0] pc_plus4;
    logic [31:0] store_data;   // forwarded rs2
    logic [31:0] next_pc;
    logic        is_halt;
    logic        trap;
    logic [3:0]  trap_cause;
  } ex_mem_t;

  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] instr;
    logic [4:0]  rd;
    logic        reg_write;
    logic [31:0] wb_value;
    logic [31:0] next_pc;
    logic [31:0] mem_addr;
    logic [3:0]  mem_rmask;
    logic [3:0]  mem_wmask;
    logic [31:0] mem_wdata;
    logic        is_halt;
    logic        trap;
    logic [3:0]  trap_cause;
  } mem_wb_t;

  logic [31:0] pc;
  logic        fetch_stop;     // set once a halting instruction is in flight
  if_id_t      if_id;
  id_ex_t      id_ex;
  ex_mem_t     ex_mem;
  mem_wb_t     mem_wb;

  // Hazard control, computed below
  logic stall, flush;
  logic mem_wait;              // MEM is waiting for its response: freeze

  // ===========================================================================
  // IF
  // ===========================================================================
  logic        if_sent;        // fetch accepted, response still to come
  logic        if_kill;        // drop the response of the fetch in progress
  logic [31:0] if_kill_addr;
  logic        ibuf_valid;     // fetched instruction that ID could not take yet
  logic [31:0] ibuf_instr;

  assign dbg_pc         = pc;
  assign imem_req_valid = !rst && !if_sent && !ibuf_valid && (if_kill || !fetch_stop);
  assign imem_req_addr  = if_kill ? if_kill_addr : pc;

  logic        if_ready, if_take, if_flush, if_unfinished;
  logic [31:0] if_instr;
  assign if_ready      = ibuf_valid || (imem_resp_valid && !if_kill);
  assign if_instr      = ibuf_valid ? ibuf_instr : imem_resp_rdata;
  assign if_flush      = flush && !mem_wait;
  assign if_take       = if_ready && !flush && !stall && !mem_wait;
  assign if_unfinished = (imem_req_valid || if_sent) && !imem_resp_valid;

  always_ff @(posedge clk) begin
    if (rst) begin
      if_sent    <= 1'b0;
      if_kill    <= 1'b0;
      ibuf_valid <= 1'b0;
    end else begin
      if (imem_resp_valid)                       if_sent <= 1'b0;
      else if (imem_req_valid && imem_req_ready) if_sent <= 1'b1;

      if (if_flush && if_unfinished) begin
        if_kill      <= 1'b1;
        if_kill_addr <= imem_req_addr;
      end else if (imem_resp_valid) begin
        if_kill <= 1'b0;
      end

      if (if_flush || if_take) begin
        ibuf_valid <= 1'b0;
      end else if (imem_resp_valid && !if_kill) begin
        ibuf_valid <= 1'b1;
        ibuf_instr <= imem_resp_rdata;
      end
    end
  end

  // ===========================================================================
  // ID
  // ===========================================================================
  logic [31:0] id_instr;
  logic [4:0]  id_rs1, id_rs2, id_rd;
  assign id_instr = if_id.instr;
  assign id_rs1   = id_instr[19:15];
  assign id_rs2   = id_instr[24:20];
  assign id_rd    = id_instr[11:7];

  logic        d_reg_write, d_opb_imm, d_mem_read, d_mem_write;
  logic        d_is_branch, d_is_jal, d_is_jalr, d_is_ecall, d_is_ebreak, d_illegal;
  opa_sel_e    d_opa_sel;
  alu_op_e     d_alu_op;
  imm_sel_e    d_imm_sel;
  wb_sel_e     d_wb_sel;
  logic [31:0] d_imm;

  cf_decoder u_dec (
    .instr     (id_instr),
    .reg_write (d_reg_write),
    .opa_sel   (d_opa_sel),
    .opb_imm   (d_opb_imm),
    .alu_op    (d_alu_op),
    .imm_sel   (d_imm_sel),
    .wb_sel    (d_wb_sel),
    .mem_read  (d_mem_read),
    .mem_write (d_mem_write),
    .is_branch (d_is_branch),
    .is_jal    (d_is_jal),
    .is_jalr   (d_is_jalr),
    .is_ecall  (d_is_ecall),
    .is_ebreak (d_is_ebreak),
    .illegal   (d_illegal)
  );

  cf_imm_gen u_imm (.instr(id_instr), .sel(d_imm_sel), .imm(d_imm));

  // Which source registers the instruction really reads. Used so that a
  // load-use stall only happens when a register is actually needed.
  logic id_uses_rs1, id_uses_rs2;
  always_comb begin
    case (id_instr[6:0])
      OPC_JALR, OPC_LOAD, OPC_OP_IMM: begin id_uses_rs1 = 1'b1; id_uses_rs2 = 1'b0; end
      OPC_BRANCH, OPC_STORE, OPC_OP:  begin id_uses_rs1 = 1'b1; id_uses_rs2 = 1'b1; end
      default:                        begin id_uses_rs1 = 1'b0; id_uses_rs2 = 1'b0; end
    endcase
  end

  // Register file: read in ID, written from WB.
  logic [31:0] rf_rdata1, rf_rdata2, wb_value;
  logic        rf_we;

  cf_regfile u_rf (
    .clk    (clk),
    .rst    (rst),
    .raddr1 (id_rs1),
    .rdata1 (rf_rdata1),
    .raddr2 (id_rs2),
    .rdata2 (rf_rdata2),
    .we     (rf_we),
    .waddr  (mem_wb.rd),
    .wdata  (wb_value)
  );

  // WB -> ID bypass: the register file is written at the end of the cycle,
  // so an instruction in ID would otherwise read the stale value.
  logic [31:0] id_rs1_val, id_rs2_val;
  assign id_rs1_val = (rf_we && mem_wb.rd == id_rs1) ? wb_value : rf_rdata1;
  assign id_rs2_val = (rf_we && mem_wb.rd == id_rs2) ? wb_value : rf_rdata2;

  // ===========================================================================
  // EX
  // ===========================================================================
  // Forwarding. Priority goes to the youngest producer (EX/MEM). A load in
  // EX/MEM is never forwarded from here: the load-use stall guarantees the
  // consumer waits until the load is in MEM/WB.
  logic [31:0] exmem_result;
  assign exmem_result = (ex_mem.wb_sel == WB_PC4) ? ex_mem.pc_plus4 : ex_mem.alu_y;

  logic fwd_exmem_rs1, fwd_exmem_rs2, fwd_memwb_rs1, fwd_memwb_rs2;
  assign fwd_exmem_rs1 = ex_mem.valid && ex_mem.reg_write && (ex_mem.rd != 5'd0) && (ex_mem.rd == id_ex.rs1);
  assign fwd_exmem_rs2 = ex_mem.valid && ex_mem.reg_write && (ex_mem.rd != 5'd0) && (ex_mem.rd == id_ex.rs2);
  assign fwd_memwb_rs1 = rf_we && (mem_wb.rd == id_ex.rs1);
  assign fwd_memwb_rs2 = rf_we && (mem_wb.rd == id_ex.rs2);

  logic [31:0] ex_rs1, ex_rs2;
  always_comb begin
    if (fwd_exmem_rs1)      ex_rs1 = exmem_result;
    else if (fwd_memwb_rs1) ex_rs1 = wb_value;
    else                    ex_rs1 = id_ex.rs1_val;

    if (fwd_exmem_rs2)      ex_rs2 = exmem_result;
    else if (fwd_memwb_rs2) ex_rs2 = wb_value;
    else                    ex_rs2 = id_ex.rs2_val;
  end

  logic [31:0] alu_a, alu_b, alu_y;
  always_comb begin
    case (id_ex.opa_sel)
      OPA_PC:   alu_a = id_ex.pc;
      OPA_ZERO: alu_a = 32'b0;
      default:  alu_a = ex_rs1;
    endcase
  end
  assign alu_b = id_ex.opb_imm ? id_ex.imm : ex_rs2;

  cf_alu u_alu (.op(id_ex.alu_op), .a(alu_a), .b(alu_b), .y(alu_y));

  logic br_taken;
  cf_branch_unit u_br (.funct3(id_ex.instr[14:12]), .rs1(ex_rs1), .rs2(ex_rs2), .taken(br_taken));

  logic [31:0] ex_pc_plus4, ex_target, ex_next_pc;
  logic        ex_jump;
  assign ex_pc_plus4 = id_ex.pc + 32'd4;
  assign ex_target   = id_ex.is_jalr ? {alu_y[31:1], 1'b0} : (id_ex.pc + id_ex.imm);
  assign ex_jump     = id_ex.is_jal || id_ex.is_jalr || (id_ex.is_branch && br_taken);
  assign ex_next_pc  = ex_jump ? ex_target : ex_pc_plus4;

  // Alignment check for loads/stores (reuses the LSU's rule).
  logic ex_mem_misaligned;
  /* verilator lint_off PINCONNECTEMPTY */
  cf_lsu u_lsu_ex (
    .funct3     (id_ex.instr[14:12]),
    .addr       (alu_y),
    .store_data (32'b0),
    .mem_rdata  (32'b0),
    .byte_en    (),
    .mem_wdata  (),
    .load_data  (),
    .misaligned (ex_mem_misaligned)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  logic       ex_trap;
  logic [3:0] ex_trap_cause;
  always_comb begin
    ex_trap       = 1'b0;
    ex_trap_cause = 4'd0;
    if (id_ex.illegal) begin
      ex_trap = 1'b1; ex_trap_cause = CAUSE_ILLEGAL_INSN;
    end else if (ex_jump && ex_target[1:0] != 2'b00) begin
      ex_trap = 1'b1; ex_trap_cause = CAUSE_INSN_MISALIGNED;
    end else if (id_ex.mem_read && ex_mem_misaligned) begin
      ex_trap = 1'b1; ex_trap_cause = CAUSE_LOAD_MISALIGNED;
    end else if (id_ex.mem_write && ex_mem_misaligned) begin
      ex_trap = 1'b1; ex_trap_cause = CAUSE_STORE_MISALIGNED;
    end
  end

  // Control decisions made in EX.
  logic ex_redirect, ex_stop;
  assign ex_redirect = id_ex.valid && ex_jump && !ex_trap;
  assign ex_stop     = id_ex.valid && (ex_trap || id_ex.is_halt);

  // ===========================================================================
  // MEM
  // ===========================================================================
  logic [3:0]  mem_be;
  logic [31:0] mem_store_wdata, mem_load_data;
  /* verilator lint_off PINCONNECTEMPTY */
  cf_lsu u_lsu_mem (
    .funct3     (ex_mem.instr[14:12]),
    .addr       (ex_mem.alu_y),
    .store_data (ex_mem.store_data),
    .mem_rdata  (dmem_resp_rdata),
    .byte_en    (mem_be),
    .mem_wdata  (mem_store_wdata),
    .load_data  (mem_load_data),
    .misaligned ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  logic mem_active;
  assign mem_active = ex_mem.valid && !ex_mem.trap && !halted && !rst;

  logic mem_access, mem_sent;  // mem_sent: accepted, response still to come
  assign mem_access = mem_active && (ex_mem.mem_read || ex_mem.mem_write);
  assign mem_wait   = mem_access && !dmem_resp_valid;

  always_ff @(posedge clk) begin
    if (rst || dmem_resp_valid)                mem_sent <= 1'b0;
    else if (dmem_req_valid && dmem_req_ready) mem_sent <= 1'b1;
  end

  assign dmem_req_valid = mem_access && !mem_sent;
  assign dmem_req_addr  = ex_mem.alu_y;
  assign dmem_req_we    = ex_mem.mem_write;
  assign dmem_req_be    = ex_mem.mem_write ? mem_be : 4'b0000;
  assign dmem_req_wdata = mem_store_wdata;

  logic [31:0] mem_result;
  always_comb begin
    case (ex_mem.wb_sel)
      WB_MEM:  mem_result = mem_load_data;
      WB_PC4:  mem_result = ex_mem.pc_plus4;
      default: mem_result = ex_mem.alu_y;
    endcase
  end

  // ===========================================================================
  // WB
  // ===========================================================================
  assign wb_value = mem_wb.wb_value;
  assign rf_we    = mem_wb.valid && mem_wb.reg_write && !mem_wb.trap && !halted
                    && (mem_wb.rd != 5'd0);

  // ===========================================================================
  // Hazard unit
  // ===========================================================================
  // Load-use: the instruction in ID needs a register that the load in EX
  // has not produced yet.
  assign stall = id_ex.valid && id_ex.mem_read && (id_ex.rd != 5'd0) && if_id.valid &&
                 ((id_uses_rs1 && id_rs1 == id_ex.rd) || (id_uses_rs2 && id_rs2 == id_ex.rd));

  // Anything younger than a redirecting or halting instruction in EX is
  // on the wrong path.
  assign flush = ex_redirect || ex_stop;

  // Each lost cycle is reported once. A fetch bubble counts when it moves from
  // ID to EX: one that a redirect or halt would have flushed anyway is not
  // extra time.
  assign stall_load_use = stall && !flush && !halted && !mem_wait;
  assign flush_redirect = ex_redirect && !halted && !mem_wait;
  assign stall_fetch    = if_id.fetch_bubble && !flush && !halted && !mem_wait;
  assign stall_data     = mem_wait;

  // ===========================================================================
  // Sequential logic
  // ===========================================================================
  always_ff @(posedge clk) begin
    if (rst) begin
      pc          <= RESET_PC;
      fetch_stop  <= 1'b0;
      if_id.valid <= 1'b0;
      if_id.fetch_bubble <= 1'b0;
      id_ex.valid <= 1'b0;
      ex_mem.valid <= 1'b0;
      mem_wb.valid <= 1'b0;
      halted      <= 1'b0;
      trapped     <= 1'b0;
      trap_cause  <= 4'd0;
    end else if (mem_wait) begin
      // ---------------- frozen, WB drains ----------------
      mem_wb.valid <= 1'b0;
      // The producer in WB leaves now, so EX has to keep the forwarded value.
      if (fwd_memwb_rs1) id_ex.rs1_val <= wb_value;
      if (fwd_memwb_rs2) id_ex.rs2_val <= wb_value;
    end else if (!halted) begin
      // ---------------- PC and IF/ID ----------------
      if (!stall || flush) if_id.fetch_bubble <= 1'b0;
      if (ex_redirect) begin
        pc          <= ex_target;
        if_id.valid <= 1'b0;
      end else if (ex_stop) begin
        fetch_stop  <= 1'b1;
        if_id.valid <= 1'b0;
      end else if (stall) begin
        // hold pc and if_id
      end else if (fetch_stop) begin
        if_id.valid <= 1'b0;
      end else if (if_ready) begin
        pc          <= pc + 32'd4;
        if_id.valid <= 1'b1;
        if_id.pc    <= pc;
        if_id.instr <= if_instr;
      end else begin
        if_id.valid        <= 1'b0;
        if_id.fetch_bubble <= 1'b1;
      end

      // ---------------- ID/EX ----------------
      if (flush || stall) begin
        id_ex.valid <= 1'b0;
      end else begin
        id_ex.valid     <= if_id.valid;
        id_ex.pc        <= if_id.pc;
        id_ex.instr     <= if_id.instr;
        id_ex.rs1       <= id_rs1;
        id_ex.rs2       <= id_rs2;
        id_ex.rd        <= id_rd;
        id_ex.uses_rs1  <= id_uses_rs1;
        id_ex.uses_rs2  <= id_uses_rs2;
        id_ex.rs1_val   <= id_rs1_val;
        id_ex.rs2_val   <= id_rs2_val;
        id_ex.imm       <= d_imm;
        id_ex.reg_write <= d_reg_write;
        id_ex.opa_sel   <= d_opa_sel;
        id_ex.opb_imm   <= d_opb_imm;
        id_ex.alu_op    <= d_alu_op;
        id_ex.wb_sel    <= d_wb_sel;
        id_ex.mem_read  <= d_mem_read;
        id_ex.mem_write <= d_mem_write;
        id_ex.is_branch <= d_is_branch;
        id_ex.is_jal    <= d_is_jal;
        id_ex.is_jalr   <= d_is_jalr;
        id_ex.is_halt   <= d_is_ecall || d_is_ebreak;
        id_ex.illegal   <= d_illegal;
      end

      // ---------------- EX/MEM ----------------
      ex_mem.valid      <= id_ex.valid;
      ex_mem.pc         <= id_ex.pc;
      ex_mem.instr      <= id_ex.instr;
      ex_mem.rd         <= id_ex.rd;
      ex_mem.reg_write  <= id_ex.reg_write && !ex_trap;
      ex_mem.wb_sel     <= id_ex.wb_sel;
      ex_mem.mem_read   <= id_ex.mem_read && !ex_trap;
      ex_mem.mem_write  <= id_ex.mem_write && !ex_trap;
      ex_mem.alu_y      <= alu_y;
      ex_mem.pc_plus4   <= ex_pc_plus4;
      ex_mem.store_data <= ex_rs2;
      ex_mem.next_pc    <= ex_next_pc;
      ex_mem.is_halt    <= id_ex.is_halt && !ex_trap;
      ex_mem.trap       <= ex_trap;
      ex_mem.trap_cause <= ex_trap_cause;

      // ---------------- MEM/WB ----------------
      mem_wb.valid      <= ex_mem.valid;
      mem_wb.pc         <= ex_mem.pc;
      mem_wb.instr      <= ex_mem.instr;
      mem_wb.rd         <= ex_mem.rd;
      mem_wb.reg_write  <= ex_mem.reg_write;
      mem_wb.wb_value   <= mem_result;
      mem_wb.next_pc    <= ex_mem.next_pc;
      mem_wb.mem_addr   <= (ex_mem.mem_read || ex_mem.mem_write) ? ex_mem.alu_y : 32'd0;
      mem_wb.mem_rmask  <= ex_mem.mem_read  ? mem_be : 4'b0000;
      mem_wb.mem_wmask  <= ex_mem.mem_write ? mem_be : 4'b0000;
      mem_wb.mem_wdata  <= ex_mem.mem_write ? mem_store_wdata : 32'd0;
      mem_wb.is_halt    <= ex_mem.is_halt;
      mem_wb.trap       <= ex_mem.trap;
      mem_wb.trap_cause <= ex_mem.trap_cause;

      // ---------------- halt at WB ----------------
      if (mem_wb.valid && mem_wb.trap) begin
        halted     <= 1'b1;
        trapped    <= 1'b1;
        trap_cause <= mem_wb.trap_cause;
      end else if (mem_wb.valid && mem_wb.is_halt) begin
        halted     <= 1'b1;
      end
    end
  end

  // ===========================================================================
  // Retirement trace (from WB)
  // ===========================================================================
  logic wb_writes_rd;
  assign wb_writes_rd = mem_wb.reg_write && (mem_wb.rd != 5'd0);

  assign ret_valid     = mem_wb.valid && !mem_wb.trap && !halted && !rst;
  assign ret_trap      = mem_wb.valid &&  mem_wb.trap && !halted && !rst;
  assign ret_pc        = mem_wb.pc;
  assign ret_insn      = mem_wb.instr;
  assign ret_rd        = wb_writes_rd ? mem_wb.rd : 5'd0;
  assign ret_rd_wdata  = wb_writes_rd ? mem_wb.wb_value : 32'd0;
  assign ret_next_pc   = mem_wb.next_pc;
  assign ret_mem_addr  = mem_wb.mem_addr;
  assign ret_mem_rmask = mem_wb.mem_rmask;
  assign ret_mem_wmask = mem_wb.mem_wmask;
  assign ret_mem_wdata = mem_wb.mem_wdata;

endmodule
