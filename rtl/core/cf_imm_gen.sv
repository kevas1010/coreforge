// -----------------------------------------------------------------------------
// CoreForge: immediate generator (combinational)
//
// Implements the five immediate formats in RISC-V Unprivileged spec section
// 2.3 ("Immediate Encoding Variants"). The sign bit is always instr[31], which
// is why the spec scrambles the B and J immediates the way it does.
// -----------------------------------------------------------------------------
module cf_imm_gen
  import cf_pkg::*;
(
  /* verilator lint_off UNUSEDSIGNAL */  // opcode bits never hold immediate data
  input  logic [31:0] instr,
  /* verilator lint_on UNUSEDSIGNAL */
  input  imm_sel_e    sel,
  output logic [31:0] imm
);

  always_comb begin
    case (sel)
      IMM_I:   imm = {{21{instr[31]}}, instr[30:20]};
      IMM_S:   imm = {{21{instr[31]}}, instr[30:25], instr[11:7]};
      IMM_B:   imm = {{20{instr[31]}}, instr[7], instr[30:25], instr[11:8], 1'b0};
      IMM_U:   imm = {instr[31:12], 12'b0};
      IMM_J:   imm = {{12{instr[31]}}, instr[19:12], instr[20], instr[30:21], 1'b0};
      default: imm = 32'b0;
    endcase
  end

endmodule
