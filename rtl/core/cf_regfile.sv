// -----------------------------------------------------------------------------
// CoreForge: 32 x 32-bit register file
//
// Two asynchronous read ports, one synchronous write port.
// x0 is hard-wired to zero: it is never written and always reads as 0.
// -----------------------------------------------------------------------------
module cf_regfile (
  input  logic        clk,
  input  logic        rst,

  input  logic [4:0]  raddr1,
  output logic [31:0] rdata1,
  input  logic [4:0]  raddr2,
  output logic [31:0] rdata2,

  input  logic        we,
  input  logic [4:0]  waddr,
  input  logic [31:0] wdata
);

  logic [31:0] regs [1:31];   // no storage for x0 at all

  assign rdata1 = (raddr1 == 5'd0) ? 32'b0 : regs[raddr1];
  assign rdata2 = (raddr2 == 5'd0) ? 32'b0 : regs[raddr2];

  // Registers are cleared on reset to make simulation deterministic. The ISA
  // does not require this; software must not rely on it.
  always_ff @(posedge clk) begin
    if (rst) begin
      for (int i = 1; i < 32; i++) regs[i] <= 32'b0;
    end else if (we && (waddr != 5'd0)) begin
      regs[waddr] <= wdata;
    end
  end

endmodule
