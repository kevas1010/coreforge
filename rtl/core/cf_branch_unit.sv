// -----------------------------------------------------------------------------
// CoreForge: branch comparator (combinational)
//
// A dedicated comparator instead of reusing the ALU keeps the ALU free to
// compute the branch target in later (pipelined) milestones.
// -----------------------------------------------------------------------------
module cf_branch_unit (
  input  logic [2:0]  funct3,
  input  logic [31:0] rs1,
  input  logic [31:0] rs2,
  output logic        taken
);

  always_comb begin
    case (funct3)
      3'b000:  taken = (rs1 == rs2);                     // BEQ
      3'b001:  taken = (rs1 != rs2);                     // BNE
      3'b100:  taken = ($signed(rs1) <  $signed(rs2));   // BLT
      3'b101:  taken = ($signed(rs1) >= $signed(rs2));   // BGE
      3'b110:  taken = (rs1 <  rs2);                     // BLTU
      3'b111:  taken = (rs1 >= rs2);                     // BGEU
      default: taken = 1'b0;                             // 010/011 illegal
    endcase
  end

endmodule
