// -----------------------------------------------------------------------------
// CoreForge: single-cycle RV32I core (milestone 1)
//
// Every instruction is fetched, decoded, executed, and committed in exactly one
// clock cycle. State updates (PC, register file, data-memory write) all happen
// on the same rising clock edge.
//
// Memory interface: two independent ports (instruction + data) with
// COMBINATIONAL read data. That is what makes single-cycle possible, and it is
// also the reason this core is not a good FPGA design as-is (see
// docs/ARCHITECTURE.md, "Why single-cycle does not map well to FPGA BRAM").
//
// Halting: ECALL and EBREAK retire and then halt the core. Any trap (illegal
// instruction, misaligned access, misaligned jump target) halts the core
// WITHOUT retiring the faulting instruction and reports trap_cause. Real M-mode
// trap handling (mtvec/mepc/mcause CSRs) is future work.
//
// The ret_* outputs describe the instruction that retires on the next rising
// edge. They exist only for verification (lock-step comparison against the
// Python reference model) and are optimised away in synthesis if unused.
// -----------------------------------------------------------------------------
module cf_core_sc
  import cf_pkg::*;
#(
  parameter logic [31:0] RESET_PC = 32'h0000_0000
) (
  input  logic        clk,
  input  logic        rst,          // synchronous, active high

  // instruction port
  output logic [31:0] imem_addr,
  input  logic [31:0] imem_rdata,

  // data port
  output logic [31:0] dmem_addr,    // byte address (memory ignores [1:0])
  output logic        dmem_re,
  output logic        dmem_we,
  output logic [3:0]  dmem_be,
  output logic [31:0] dmem_wdata,
  input  logic [31:0] dmem_rdata,

  // status
  output logic        halted,
  output logic        trapped,
  output logic [3:0]  trap_cause,

  // retirement trace (verification only)
  output logic        ret_valid,
  output logic        ret_trap,     // current instruction traps (never retires)
  output logic [31:0] ret_pc,
  output logic [31:0] ret_insn,
  output logic [4:0]  ret_rd,       // 0 when nothing is written
  output logic [31:0] ret_rd_wdata, // 0 when nothing is written
  output logic [31:0] ret_next_pc,
  output logic [31:0] ret_mem_addr,
  output logic [3:0]  ret_mem_rmask,
  output logic [3:0]  ret_mem_wmask,
  output logic [31:0] ret_mem_wdata,

  // performance / debug (always 0 here; the pipelined core drives them)
  output logic        stall_load_use,
  output logic        flush_redirect,
  output logic        stall_fetch,
  output logic        stall_mem
);

  // ---------------------------------------------------------------------------
  // Architectural state
  // ---------------------------------------------------------------------------
  logic [31:0] pc;
  logic [31:0] instr;

  // ---------------------------------------------------------------------------
  // Decode
  // ---------------------------------------------------------------------------
  logic        reg_write, opb_imm, mem_read, mem_write;
  logic        is_branch, is_jal, is_jalr, is_ecall, is_ebreak, illegal;
  opa_sel_e    opa_sel;
  alu_op_e     alu_op;
  imm_sel_e    imm_sel;
  wb_sel_e     wb_sel;

  logic [4:0]  rs1_addr, rs2_addr, rd_addr;
  logic [2:0]  funct3;

  assign imem_addr = pc;
  assign instr     = imem_rdata;
  assign rs1_addr  = instr[19:15];
  assign rs2_addr  = instr[24:20];
  assign rd_addr   = instr[11:7];
  assign funct3    = instr[14:12];

  cf_decoder u_dec (
    .instr     (instr),
    .reg_write (reg_write),
    .opa_sel   (opa_sel),
    .opb_imm   (opb_imm),
    .alu_op    (alu_op),
    .imm_sel   (imm_sel),
    .wb_sel    (wb_sel),
    .mem_read  (mem_read),
    .mem_write (mem_write),
    .is_branch (is_branch),
    .is_jal    (is_jal),
    .is_jalr   (is_jalr),
    .is_ecall  (is_ecall),
    .is_ebreak (is_ebreak),
    .illegal   (illegal)
  );

  logic [31:0] imm;
  cf_imm_gen u_imm (.instr(instr), .sel(imm_sel), .imm(imm));

  // ---------------------------------------------------------------------------
  // Register file
  // ---------------------------------------------------------------------------
  logic [31:0] rs1_val, rs2_val, rd_wdata;
  logic        rf_we;

  cf_regfile u_rf (
    .clk    (clk),
    .rst    (rst),
    .raddr1 (rs1_addr),
    .rdata1 (rs1_val),
    .raddr2 (rs2_addr),
    .rdata2 (rs2_val),
    .we     (rf_we),
    .waddr  (rd_addr),
    .wdata  (rd_wdata)
  );

  // ---------------------------------------------------------------------------
  // Execute
  // ---------------------------------------------------------------------------
  logic [31:0] alu_a, alu_b, alu_y;

  always_comb begin
    case (opa_sel)
      OPA_PC:   alu_a = pc;
      OPA_ZERO: alu_a = 32'b0;
      default:  alu_a = rs1_val;
    endcase
  end
  assign alu_b = opb_imm ? imm : rs2_val;

  cf_alu u_alu (.op(alu_op), .a(alu_a), .b(alu_b), .y(alu_y));

  logic br_taken;
  cf_branch_unit u_br (.funct3(funct3), .rs1(rs1_val), .rs2(rs2_val), .taken(br_taken));

  // ---------------------------------------------------------------------------
  // Next PC
  // ---------------------------------------------------------------------------
  logic [31:0] pc_plus4, pc_target, next_pc;
  logic        redirect;

  assign pc_plus4 = pc + 32'd4;

  // JAL and taken branches are PC-relative; JALR is register-relative with the
  // LSB cleared (spec 2.5.1). alu_y = rs1 + imm_i for JALR.
  assign pc_target = is_jalr ? {alu_y[31:1], 1'b0} : (pc + imm);
  assign redirect  = is_jal || is_jalr || (is_branch && br_taken);
  assign next_pc   = redirect ? pc_target : pc_plus4;

  // Without the C extension, a taken jump/branch to an address that is not
  // 4-byte aligned raises instruction-address-misaligned on the jump itself.
  logic target_misaligned;
  assign target_misaligned = redirect && (pc_target[1:0] != 2'b00);

  // ---------------------------------------------------------------------------
  // Memory access
  // ---------------------------------------------------------------------------
  logic [31:0] load_data, lsu_wdata;
  logic [3:0]  lsu_be;
  logic        mem_misaligned;

  cf_lsu u_lsu (
    .funct3     (funct3),
    .addr       (alu_y),
    .store_data (rs2_val),
    .mem_rdata  (dmem_rdata),
    .byte_en    (lsu_be),
    .mem_wdata  (lsu_wdata),
    .load_data  (load_data),
    .misaligned (mem_misaligned)
  );

  // ---------------------------------------------------------------------------
  // Trap detection (priority follows the privileged spec's synchronous
  // exception order: illegal instruction before address-misaligned)
  // ---------------------------------------------------------------------------
  logic       trap_now;
  logic [3:0] trap_now_cause;

  always_comb begin
    trap_now       = 1'b0;
    trap_now_cause = 4'd0;
    if (illegal) begin
      trap_now = 1'b1; trap_now_cause = CAUSE_ILLEGAL_INSN;
    end else if (target_misaligned) begin
      trap_now = 1'b1; trap_now_cause = CAUSE_INSN_MISALIGNED;
    end else if (mem_read && mem_misaligned) begin
      trap_now = 1'b1; trap_now_cause = CAUSE_LOAD_MISALIGNED;
    end else if (mem_write && mem_misaligned) begin
      trap_now = 1'b1; trap_now_cause = CAUSE_STORE_MISALIGNED;
    end
  end

  // An instruction commits only if the core is running and it does not trap.
  logic commit;
  assign commit = !rst && !halted && !trap_now;

  // ---------------------------------------------------------------------------
  // Write-back
  // ---------------------------------------------------------------------------
  always_comb begin
    case (wb_sel)
      WB_MEM:  rd_wdata = load_data;
      WB_PC4:  rd_wdata = pc_plus4;
      default: rd_wdata = alu_y;
    endcase
  end
  assign rf_we = commit && reg_write;

  assign dmem_addr  = alu_y;
  assign dmem_re    = commit && mem_read;
  assign dmem_we    = commit && mem_write;
  assign dmem_be    = mem_write ? lsu_be : 4'b0000;
  assign dmem_wdata = lsu_wdata;

  // ---------------------------------------------------------------------------
  // Sequential state
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      pc         <= RESET_PC;
      halted     <= 1'b0;
      trapped    <= 1'b0;
      trap_cause <= 4'd0;
    end else if (!halted) begin
      if (trap_now) begin
        halted     <= 1'b1;
        trapped    <= 1'b1;
        trap_cause <= trap_now_cause;
      end else begin
        pc <= next_pc;
        if (is_ecall || is_ebreak) halted <= 1'b1;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Retirement trace
  // ---------------------------------------------------------------------------
  logic writes_rd;
  assign writes_rd = reg_write && (rd_addr != 5'd0);

  assign ret_valid     = commit;
  assign ret_trap      = !rst && !halted && trap_now;
  assign stall_load_use = 1'b0;
  assign flush_redirect = 1'b0;
  assign stall_fetch    = 1'b0;
  assign stall_mem      = 1'b0;
  assign ret_pc        = pc;
  assign ret_insn      = instr;
  assign ret_rd        = writes_rd ? rd_addr  : 5'd0;
  assign ret_rd_wdata  = writes_rd ? rd_wdata : 32'd0;
  assign ret_next_pc   = next_pc;
  assign ret_mem_addr  = (mem_read || mem_write) ? alu_y : 32'd0;
  assign ret_mem_rmask = mem_read  ? lsu_be : 4'b0000;
  assign ret_mem_wmask = mem_write ? lsu_be : 4'b0000;
  assign ret_mem_wdata = mem_write ? lsu_wdata : 32'd0;

endmodule
