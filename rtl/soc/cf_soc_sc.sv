// -----------------------------------------------------------------------------
// CoreForge: simulation SoC for the single-cycle core
//
// Memory map (also in docs/ARCHITECTURE.md):
//   0x0000_0000 - 0x0000_FFFF  RAM, 64 KiB, code + data, reset PC = 0
//   0x1000_0000                CONSOLE (write-only): low byte is a character
//   anything else              unmapped: reads 0, writes ignored, and a
//                              simulation assertion fires
// -----------------------------------------------------------------------------
module cf_soc_sc #(
  parameter int    MEM_BYTES = 65536,
  parameter string INIT_HEX  = ""
) (
  input  logic        clk,
  input  logic        rst,

  output logic        halted,
  output logic        trapped,
  output logic [3:0]  trap_cause,

  // console output, one byte per cycle when console_valid is high
  output logic        console_valid,
  output logic [7:0]  console_data,

  // retirement trace, passed straight through from the core
  output logic        ret_valid,
  output logic [31:0] ret_pc,
  output logic [31:0] ret_insn,
  output logic [4:0]  ret_rd,
  output logic [31:0] ret_rd_wdata,
  output logic [31:0] ret_next_pc,
  output logic [31:0] ret_mem_addr,
  output logic [3:0]  ret_mem_rmask,
  output logic [3:0]  ret_mem_wmask,
  output logic [31:0] ret_mem_wdata
);

  localparam logic [31:0] CONSOLE_ADDR = 32'h1000_0000;

  logic [31:0] imem_addr, imem_rdata;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata, ram_rdata;
  logic        dmem_re, dmem_we;
  logic [3:0]  dmem_be;

  cf_core_sc u_core (
    .clk, .rst,
    .imem_addr, .imem_rdata,
    .dmem_addr, .dmem_re, .dmem_we, .dmem_be, .dmem_wdata, .dmem_rdata,
    .halted, .trapped, .trap_cause,
    .ret_valid, .ret_pc, .ret_insn, .ret_rd, .ret_rd_wdata, .ret_next_pc,
    .ret_mem_addr, .ret_mem_rmask, .ret_mem_wmask, .ret_mem_wdata
  );

  // --- address decode --------------------------------------------------------
  logic sel_ram, sel_console;
  assign sel_ram     = (dmem_addr < MEM_BYTES);
  assign sel_console = ({dmem_addr[31:2], 2'b00} == CONSOLE_ADDR);

  cf_mem #(.BYTES(MEM_BYTES), .INIT_HEX(INIT_HEX)) u_mem (
    .clk,
    .i_addr  (imem_addr),
    .i_rdata (imem_rdata),
    .d_addr  (dmem_addr),
    .d_we    (dmem_we && sel_ram),
    .d_be    (dmem_be),
    .d_wdata (dmem_wdata),
    .d_rdata (ram_rdata)
  );

  assign dmem_rdata = sel_ram ? ram_rdata : 32'h0;

  assign console_valid = dmem_we && sel_console && dmem_be[0];
  assign console_data  = dmem_wdata[7:0];

`ifndef SYNTHESIS
  // Bus sanity checks. These are simulation-only immediate assertions; the
  // core's concurrent SVA properties live in verification/sva/.
  always_ff @(posedge clk) begin
    if (!rst) begin
      if ((dmem_re || dmem_we) && !sel_ram && !sel_console)
        $error("CoreForge: access to unmapped address 0x%08h", dmem_addr);
      if (!halted && imem_addr >= MEM_BYTES)
        $error("CoreForge: fetch outside RAM at 0x%08h", imem_addr);
    end
  end
`endif

endmodule
