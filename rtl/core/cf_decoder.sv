// -----------------------------------------------------------------------------
// CoreForge: main decoder / control unit (purely combinational)
//
// Turns a 32-bit instruction into control signals for the datapath. Every
// encoding that RV32I does not define is flagged as illegal, so the core never
// silently executes garbage.
// -----------------------------------------------------------------------------
module cf_decoder
  import cf_pkg::*;
(
  input  logic [31:0] instr,

  output logic        reg_write,   // write rd at end of cycle
  output opa_sel_e    opa_sel,     // ALU operand A source
  output logic        opb_imm,     // ALU operand B: 1 = immediate, 0 = rs2
  output alu_op_e     alu_op,
  output imm_sel_e    imm_sel,
  output wb_sel_e     wb_sel,
  output logic        mem_read,
  output logic        mem_write,
  output logic        is_branch,
  output logic        is_jal,
  output logic        is_jalr,
  output logic        is_ecall,
  output logic        is_ebreak,
  output logic        illegal
);

  logic [6:0] opcode;
  logic [2:0] funct3;
  logic [6:0] funct7;

  assign opcode = instr[6:0];
  assign funct3 = instr[14:12];
  assign funct7 = instr[31:25];

  // funct3 -> ALU op for OP and OP-IMM (bit 30 selects SUB / SRA)
  function automatic alu_op_e f3_to_alu(input logic [2:0] f3, input logic alt);
    case (f3)
      3'b000:  return alt ? ALU_SUB : ALU_ADD;
      3'b001:  return ALU_SLL;
      3'b010:  return ALU_SLT;
      3'b011:  return ALU_SLTU;
      3'b100:  return ALU_XOR;
      3'b101:  return alt ? ALU_SRA : ALU_SRL;
      3'b110:  return ALU_OR;
      default: return ALU_AND;
    endcase
  endfunction

  always_comb begin
    // Safe defaults: an instruction that does nothing.
    reg_write = 1'b0;
    opa_sel   = OPA_RS1;
    opb_imm   = 1'b1;
    alu_op    = ALU_ADD;
    imm_sel   = IMM_I;
    wb_sel    = WB_ALU;
    mem_read  = 1'b0;
    mem_write = 1'b0;
    is_branch = 1'b0;
    is_jal    = 1'b0;
    is_jalr   = 1'b0;
    is_ecall  = 1'b0;
    is_ebreak = 1'b0;
    illegal   = 1'b0;

    case (opcode)
      OPC_LUI: begin          // rd = imm_u
        reg_write = 1'b1;
        opa_sel   = OPA_ZERO;
        imm_sel   = IMM_U;
      end

      OPC_AUIPC: begin        // rd = pc + imm_u
        reg_write = 1'b1;
        opa_sel   = OPA_PC;
        imm_sel   = IMM_U;
      end

      OPC_JAL: begin          // rd = pc + 4; pc = pc + imm_j
        reg_write = 1'b1;
        imm_sel   = IMM_J;
        wb_sel    = WB_PC4;
        is_jal    = 1'b1;
      end

      OPC_JALR: begin         // rd = pc + 4; pc = (rs1 + imm_i) & ~1
        reg_write = 1'b1;
        imm_sel   = IMM_I;
        wb_sel    = WB_PC4;
        is_jalr   = 1'b1;
        illegal   = (funct3 != 3'b000);
      end

      OPC_BRANCH: begin       // comparison done in cf_branch_unit
        imm_sel   = IMM_B;
        is_branch = 1'b1;
        illegal   = (funct3 == 3'b010) || (funct3 == 3'b011);
      end

      OPC_LOAD: begin         // rd = mem[rs1 + imm_i]
        reg_write = 1'b1;
        imm_sel   = IMM_I;
        wb_sel    = WB_MEM;
        mem_read  = 1'b1;
        // legal: LB 000, LH 001, LW 010, LBU 100, LHU 101
        illegal   = (funct3 == 3'b011) || (funct3 == 3'b110) || (funct3 == 3'b111);
      end

      OPC_STORE: begin        // mem[rs1 + imm_s] = rs2
        imm_sel   = IMM_S;
        mem_write = 1'b1;
        // legal: SB 000, SH 001, SW 010
        illegal   = (funct3[2] == 1'b1) || (funct3[1:0] == 2'b11);
      end

      OPC_OP_IMM: begin
        reg_write = 1'b1;
        imm_sel   = IMM_I;
        // Only SRAI uses instr[30] as a selector. For ADDI it is part of imm.
        alu_op    = f3_to_alu(funct3, (funct3 == 3'b101) && instr[30]);
        if (funct3 == 3'b001)       // SLLI: imm[11:5] must be 0000000
          illegal = (funct7 != 7'b0000000);
        else if (funct3 == 3'b101)  // SRLI / SRAI
          illegal = (funct7 != 7'b0000000) && (funct7 != 7'b0100000);
      end

      OPC_OP: begin
        reg_write = 1'b1;
        opb_imm   = 1'b0;
        alu_op    = f3_to_alu(funct3, instr[30]);
        // funct7 0100000 is only defined for SUB (000) and SRA (101).
        if (funct7 == 7'b0100000)
          illegal = (funct3 != 3'b000) && (funct3 != 3'b101);
        else
          illegal = (funct7 != 7'b0000000);
      end

      OPC_FENCE: begin
        // Single hart, in-order, no caches: FENCE has no visible effect.
        // FENCE.I (funct3=001) belongs to Zifencei, not implemented.
        illegal = (funct3 != 3'b000);
      end

      OPC_SYSTEM: begin
        // Only ECALL and EBREAK exist in RV32I. CSR instructions (Zicsr) are
        // not implemented in milestone 1 and are illegal.
        if (instr == 32'h0000_0073)      is_ecall  = 1'b1;
        else if (instr == 32'h0010_0073) is_ebreak = 1'b1;
        else                             illegal   = 1'b1;
      end

      default: illegal = 1'b1;
    endcase

    // Do not let an illegal instruction change any state.
    if (illegal) begin
      reg_write = 1'b0;
      mem_read  = 1'b0;
      mem_write = 1'b0;
      is_branch = 1'b0;
      is_jal    = 1'b0;
      is_jalr   = 1'b0;
    end
  end

endmodule
