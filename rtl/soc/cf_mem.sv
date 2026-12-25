// -----------------------------------------------------------------------------
// CoreForge: simulation memory: one storage array, two ports
//
//   port I: instruction fetch, combinational read
//   port D: data load/store, combinational read, synchronous byte-masked write
//
// One shared array means code and data live in the same address space (a
// von Neumann memory map), so C programs with .rodata/.data just work.
// Combinational reads are fine in simulation and for ASIC flops, but FPGA block
// RAM only supports synchronous reads, so this module is a simulation model.
// The FPGA milestone will replace it (see docs/ARCHITECTURE.md).
// -----------------------------------------------------------------------------
module cf_mem #(
  parameter int    BYTES   = 65536,
  parameter string INIT_HEX = ""
) (
  input  logic        clk,

  /* verilator lint_off UNUSEDSIGNAL */  // only the word index bits are used
  input  logic [31:0] i_addr,
  output logic [31:0] i_rdata,

  input  logic [31:0] d_addr,
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic        d_we,
  input  logic [3:0]  d_be,
  input  logic [31:0] d_wdata,
  output logic [31:0] d_rdata
);

  localparam int WORDS = BYTES / 4;
  localparam int AW    = $clog2(WORDS);

  logic [31:0] mem [0:WORDS-1];

  // Load a program. The file name can come from the INIT_HEX parameter or the
  // +HEX=<file> plusarg (the plusarg wins). Format: one 32-bit hex word per
  // line, starting at address 0 (see scripts/bin2hex.py).
  initial begin
    string hex_file;
    for (int i = 0; i < WORDS; i++) mem[i] = 32'h0;
    hex_file = INIT_HEX;
    if ($value$plusargs("HEX=%s", hex_file)) begin end
    if (hex_file != "") $readmemh(hex_file, mem);
  end

  logic [AW-1:0] i_idx, d_idx;
  assign i_idx = i_addr[AW+1:2];
  assign d_idx = d_addr[AW+1:2];

  assign i_rdata = mem[i_idx];
  assign d_rdata = mem[d_idx];

  always_ff @(posedge clk) begin
    if (d_we) begin
      for (int b = 0; b < 4; b++)
        if (d_be[b]) mem[d_idx][8*b +: 8] <= d_wdata[8*b +: 8];
    end
  end

endmodule
