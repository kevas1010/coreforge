// -----------------------------------------------------------------------------
// CoreForge: shared definitions
//
// Encodings come from "The RISC-V Instruction Set Manual, Volume I:
// Unprivileged ISA" (RV32I Base Integer Instruction Set, chapter 2) and the
// "RV32/64G Instruction Set Listings" table at the end of that manual.
// -----------------------------------------------------------------------------
package cf_pkg;

  // ---------------------------------------------------------------------------
  // Major opcodes (instr[6:0]). instr[1:0] is always 2'b11 for 32-bit encodings.
  // ---------------------------------------------------------------------------
  localparam logic [6:0] OPC_LUI    = 7'b0110111;
  localparam logic [6:0] OPC_AUIPC  = 7'b0010111;
  localparam logic [6:0] OPC_JAL    = 7'b1101111;
  localparam logic [6:0] OPC_JALR   = 7'b1100111;
  localparam logic [6:0] OPC_BRANCH = 7'b1100011;
  localparam logic [6:0] OPC_LOAD   = 7'b0000011;
  localparam logic [6:0] OPC_STORE  = 7'b0100011;
  localparam logic [6:0] OPC_OP_IMM = 7'b0010011;
  localparam logic [6:0] OPC_OP     = 7'b0110011;
  localparam logic [6:0] OPC_FENCE  = 7'b0001111;
  localparam logic [6:0] OPC_SYSTEM = 7'b1110011;

  // ---------------------------------------------------------------------------
  // ALU operations. The encoding is internal to CoreForge (not from the spec).
  // ---------------------------------------------------------------------------
  typedef enum logic [3:0] {
    ALU_ADD  = 4'd0,
    ALU_SUB  = 4'd1,
    ALU_SLL  = 4'd2,
    ALU_SLT  = 4'd3,
    ALU_SLTU = 4'd4,
    ALU_XOR  = 4'd5,
    ALU_SRL  = 4'd6,
    ALU_SRA  = 4'd7,
    ALU_OR   = 4'd8,
    ALU_AND  = 4'd9
  } alu_op_e;

  // Which immediate format the instruction uses (spec section 2.3).
  typedef enum logic [2:0] {
    IMM_I = 3'd0,
    IMM_S = 3'd1,
    IMM_B = 3'd2,
    IMM_U = 3'd3,
    IMM_J = 3'd4
  } imm_sel_e;

  // ALU operand A source.
  typedef enum logic [1:0] {
    OPA_RS1  = 2'd0,
    OPA_PC   = 2'd1,
    OPA_ZERO = 2'd2
  } opa_sel_e;

  // Register write-back source.
  typedef enum logic [1:0] {
    WB_ALU = 2'd0,
    WB_MEM = 2'd1,
    WB_PC4 = 2'd2
  } wb_sel_e;

  // Trap causes. Values match the RISC-V privileged spec mcause codes so the
  // later milestones can adopt real M-mode traps without renumbering.
  localparam logic [3:0] CAUSE_INSN_MISALIGNED  = 4'd0;
  localparam logic [3:0] CAUSE_ILLEGAL_INSN     = 4'd2;
  localparam logic [3:0] CAUSE_LOAD_MISALIGNED  = 4'd4;
  localparam logic [3:0] CAUSE_STORE_MISALIGNED = 4'd6;

endpackage
