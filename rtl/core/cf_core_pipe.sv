// -----------------------------------------------------------------------------
// CoreForge: five-stage pipelined RV32I core (milestone 2)
//
//   IF  : fetch request at pc
//   ID  : decode, immediate, register read (with WB -> ID bypass)
//   EX  : forwarding muxes, ALU, branch compare, branch/jump resolution,
//         trap detection
//   MEM : data memory request (load or store)
//   WB  : register write-back, retirement trace, halt
//
// Memory interface: both ports use a ready/valid handshake, so memory can
// take any number of cycles (see "Memory handshake" in docs/ARCHITECTURE.md).
//   request : req_valid / req_ready, plus address (and we, be, wdata for data).
//             Accepted on a cycle with req_valid && req_ready. Once req_valid
//             is high, it and the request fields stay unchanged until accepted.
//   response: resp_valid / resp_ready, plus rdata. Taken on a cycle with
//             resp_valid && resp_ready. It can come in the same cycle as the
//             request (zero latency) or any number of cycles later.
// Each port has at most one request outstanding.
//   * IF waiting: pc holds and IF/ID gets a bubble each cycle. The rest of
//     the pipeline keeps moving.
//   * MEM waiting: pc, IF/ID, ID/EX and EX/MEM freeze and MEM/WB gets a
//     bubble. A frozen EX keeps refreshing its operands from the forwarding
//     muxes, so a value forwarded from WB in the first frozen cycle is kept.
//   * A redirect or stop while a fetch is outstanding: the fetch still
//     completes and its instruction is thrown away.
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
// The port list matches cf_core_sc, plus ret_trap, so the same SoC and
// testbench drive both cores.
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
  output logic [31:0] imem_addr,
  input  logic        imem_resp_valid,
  output logic        imem_resp_ready,
  input  logic [31:0] imem_rdata,

  output logic        dmem_req_valid,
  input  logic        dmem_req_ready,
  output logic [31:0] dmem_addr,
  output logic        dmem_we,        // request is a store (valid with dmem_req_valid)
  output logic [3:0]  dmem_be,
  output logic [31:0] dmem_wdata,
  input  logic        dmem_resp_valid,
  output logic        dmem_resp_ready,
  input  logic [31:0] dmem_rdata,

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
  output logic        stall_fetch,    // a fetch bubble moves into EX (one lost cycle)
  output logic        stall_mem       // the pipeline is frozen waiting on a load or store
);

  // ===========================================================================
  // Pipeline registers
  // ===========================================================================
  typedef struct packed {
    logic        valid;
    logic        fetch_bubble;  // bubble because the fetch hadn't returned (for the counter)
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
  logic mem_wait;   // MEM is waiting for data memory: everything above WB freezes
  logic adv;        // the pipeline above WB moves this cycle
  assign adv = !mem_wait;

  assign dbg_pc = pc;

  // ===========================================================================
  // IF
  // ===========================================================================
  // A small state machine tracks the one fetch that can be outstanding:
  //   F_IDLE : nothing outstanding
  //   F_REQ  : request presented, not yet accepted (address held in f_addr)
  //   F_WAIT : request accepted, response not yet taken
  // A new request only starts on a cycle where IF/ID could take the
  // instruction (if_go). With zero-latency memory the response then arrives
  // in the same cycle, so the timing is the same as a combinational memory.
  typedef enum logic [1:0] {F_IDLE, F_REQ, F_WAIT} fetch_state_e;
  fetch_state_e f_state, f_state_next;
  logic [31:0]  f_addr;
  logic         f_discard;       // the outstanding fetch is on the wrong path
  logic         if_go;           // IF/ID can take a new instruction this cycle
  logic         f_issue, f_accept, f_taken, if_got;

  assign if_go   = !rst && !halted && !fetch_stop && adv && !stall && !flush;
  assign f_issue = (f_state == F_IDLE) && if_go;

  assign imem_req_valid  = f_issue || (f_state == F_REQ);
  assign imem_addr       = (f_state == F_IDLE) ? pc : f_addr;
  assign imem_resp_ready = f_discard || if_go;

  assign f_accept = imem_req_valid && imem_req_ready;
  assign f_taken  = imem_resp_valid && imem_resp_ready;
  // The instruction at pc arrived and goes into IF/ID this cycle.
  assign if_got   = f_taken && !f_discard;

  always_comb begin
    f_state_next = f_state;
    case (f_state)
      F_IDLE: if (f_issue) f_state_next = !f_accept ? F_REQ : (f_taken ? F_IDLE : F_WAIT);
      F_REQ:  if (f_accept) f_state_next = f_taken ? F_IDLE : F_WAIT;
      F_WAIT: if (f_taken) f_state_next = F_IDLE;
      default: f_state_next = F_IDLE;
    endcase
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
    .mem_rdata  (dmem_rdata),
    .byte_en    (mem_be),
    .mem_wdata  (mem_store_wdata),
    .load_data  (mem_load_data),
    .misaligned ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  logic mem_active;
  assign mem_active = ex_mem.valid && !ex_mem.trap && !halted && !rst;

  // One data request per load or store. d_pending is set once the request
  // is accepted, so a store is sent exactly once however long memory takes.
  logic mem_needs, d_pending, d_accept, d_taken, mem_done;
  assign mem_needs = mem_active && (ex_mem.mem_read || ex_mem.mem_write);

  assign dmem_req_valid  = mem_needs && !d_pending;
  assign dmem_addr       = ex_mem.alu_y;
  assign dmem_we         = ex_mem.mem_write;
  assign dmem_be         = ex_mem.mem_write ? mem_be : 4'b0000;
  assign dmem_wdata      = mem_store_wdata;
  assign dmem_resp_ready = 1'b1;   // MEM always takes its response at once

  assign d_accept = dmem_req_valid && dmem_req_ready;
  assign d_taken  = dmem_resp_valid && dmem_resp_ready;
  assign mem_done = mem_needs && d_taken;
  assign mem_wait = mem_needs && !mem_done;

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

  // Counted only on cycles where the pipeline moves, so a stall or redirect
  // that sits in a frozen pipeline is counted once.
  assign stall_load_use = stall && !flush && !halted && adv;
  assign flush_redirect = ex_redirect && !halted && adv;

  // Memory stall counters. Each cycle lost to memory is counted once:
  //  * stall_mem: every cycle MEM waits, since each one puts a bubble in WB.
  //  * stall_fetch: a bubble that IF made while waiting for an instruction,
  //    counted when it moves into EX. Counting it there rather than when it
  //    was made skips bubbles that a redirect or a halt throws away anyway,
  //    which keeps the cycle formula in docs/ARCHITECTURE.md exact.
  assign stall_mem   = mem_wait && !halted;
  assign stall_fetch = adv && !flush && !stall && !halted && !if_id.valid && if_id.fetch_bubble;

  // ===========================================================================
  // Sequential logic
  // ===========================================================================
  always_ff @(posedge clk) begin
    if (rst) begin
      pc          <= RESET_PC;
      f_state     <= F_IDLE;
      f_addr      <= RESET_PC;
      f_discard   <= 1'b0;
      d_pending   <= 1'b0;
      fetch_stop  <= 1'b0;
      if_id.valid <= 1'b0;
      if_id.fetch_bubble <= 1'b0;
      id_ex.valid <= 1'b0;
      ex_mem.valid <= 1'b0;
      mem_wb.valid <= 1'b0;
      halted      <= 1'b0;
      trapped     <= 1'b0;
      trap_cause  <= 4'd0;
    end else begin
      // ---------------- memory handshakes ----------------
      // These run even after a halt, so an outstanding fetch that is being
      // thrown away can still complete.
      f_state <= f_state_next;
      if (f_issue) f_addr <= pc;
      // Remember to throw the outstanding fetch away if it was started on a
      // path that a redirect or stop has just abandoned.
      f_discard <= (f_state_next != F_IDLE) && (f_discard || (flush && adv && !halted));
      d_pending <= (d_pending || d_accept) && !d_taken;
    end

    if (!rst && !halted) begin
      // ---------------- PC and IF/ID ----------------
      if (adv) begin
        if (ex_redirect) begin
          pc          <= ex_target;
          if_id.valid <= 1'b0;
          if_id.fetch_bubble <= 1'b0;
        end else if (ex_stop) begin
          fetch_stop  <= 1'b1;
          if_id.valid <= 1'b0;
          if_id.fetch_bubble <= 1'b0;
        end else if (stall) begin
          // hold pc and if_id
        end else if (fetch_stop) begin
          if_id.valid <= 1'b0;
          if_id.fetch_bubble <= 1'b0;
        end else if (if_got) begin
          pc          <= pc + 32'd4;
          if_id.valid <= 1'b1;
          if_id.fetch_bubble <= 1'b0;
          if_id.pc    <= pc;
          if_id.instr <= imem_rdata;
        end else begin
          // waiting for the fetch: hold pc, bubble into ID
          if_id.valid <= 1'b0;
          if_id.fetch_bubble <= 1'b1;
        end
      end

      // ---------------- ID/EX ----------------
      if (!adv) begin
        // Frozen behind a MEM wait. Keep the operands current: the value
        // forwarded from WB this cycle is gone next cycle, because WB gets
        // a bubble while MEM waits.
        id_ex.rs1_val <= ex_rs1;
        id_ex.rs2_val <= ex_rs2;
      end else if (flush || stall) begin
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
      if (adv) begin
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
      end

      // ---------------- MEM/WB ----------------
      if (!adv) begin
        mem_wb.valid <= 1'b0;   // MEM is waiting: nothing reaches WB
      end else begin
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
      end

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
