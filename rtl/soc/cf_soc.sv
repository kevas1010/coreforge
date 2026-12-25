// -----------------------------------------------------------------------------
// CoreForge: simulation SoC
//
// Wraps either core with the memory model and console register.
//   PIPELINED = 0 : cf_core_sc   (milestone 1, single-cycle)
//   PIPELINED = 1 : cf_core_pipe (milestone 2, five-stage pipeline)
//
// The single-cycle core always reads cf_mem directly. The pipeline reaches RAM
// over ready/valid ports, and EXT_MEM picks what answers them:
//   EXT_MEM = 0 : cf_mem behind cf_mem_resp, MEM_LATENCY cycles per request
//   EXT_MEM = 1 : the ext_* ports, driven by a Python model in the testbench
// The console is not RAM. It answers in the same cycle in every configuration.
//
// Memory map (also in docs/ARCHITECTURE.md):
//   0x0000_0000 - 0x0000_FFFF  RAM, 64 KiB, code + data, reset PC = 0
//   0x1000_0000                CONSOLE (write-only): low byte is a character
//   anything else              unmapped: reads 0, writes ignored, and a
//                              simulation assertion fires
// -----------------------------------------------------------------------------
module cf_soc #(
  parameter int    PIPELINED = 0,
  parameter int    MEM_BYTES = 65536,
  parameter string INIT_HEX  = "",
  parameter int    EXT_MEM     = 0,
  parameter int    MEM_LATENCY = 0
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
  output logic        ret_trap,
  output logic [31:0] ret_pc,
  output logic [31:0] ret_insn,
  output logic [4:0]  ret_rd,
  output logic [31:0] ret_rd_wdata,
  output logic [31:0] ret_next_pc,
  output logic [31:0] ret_mem_addr,
  output logic [3:0]  ret_mem_rmask,
  output logic [3:0]  ret_mem_wmask,
  output logic [31:0] ret_mem_wdata,

  // external RAM, used when EXT_MEM = 1
  output logic        ext_i_req_valid,
  output logic [31:0] ext_i_req_addr,
  output logic        ext_d_req_valid,
  output logic [31:0] ext_d_req_addr,
  output logic        ext_d_req_we,
  output logic [3:0]  ext_d_req_be,
  output logic [31:0] ext_d_req_wdata,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic        ext_i_req_ready,
  input  logic        ext_i_resp_valid,
  input  logic [31:0] ext_i_resp_rdata,
  input  logic        ext_d_req_ready,
  input  logic        ext_d_resp_valid,
  input  logic [31:0] ext_d_resp_rdata,
  /* verilator lint_on UNUSEDSIGNAL */

  // debug / performance
  output logic [31:0] dbg_pc,
  output logic        stall_load_use,
  output logic        flush_redirect,
  output logic        stall_fetch,
  output logic        stall_data
);

  localparam logic [31:0] CONSOLE_ADDR = 32'h1000_0000;

  // Signals shared by both cores. For the pipeline, dmem_re and dmem_we are
  // high only in the cycle a request is accepted.
  logic [31:0] imem_addr, dmem_addr, dmem_wdata;
  /* verilator lint_off UNUSEDSIGNAL */  // unused when EXT_MEM = 1
  logic [31:0] imem_rdata, ram_rdata;
  /* verilator lint_on UNUSEDSIGNAL */
  logic        imem_re, dmem_re, dmem_we;
  logic [3:0]  dmem_be;

  logic sel_ram, sel_console;
  assign sel_ram     = (dmem_addr < MEM_BYTES);
  assign sel_console = ({dmem_addr[31:2], 2'b00} == CONSOLE_ADDR);

  if (PIPELINED != 0) begin : g_core
    logic        i_req_valid, i_req_ready, i_resp_valid;
    logic        d_req_valid, d_req_ready, d_req_we, d_resp_valid;
    logic [31:0] i_resp_rdata, d_resp_rdata;

    cf_core_pipe u_core (
      .clk, .rst,
      .imem_req_valid  (i_req_valid),
      .imem_req_ready  (i_req_ready),
      .imem_req_addr   (imem_addr),
      .imem_resp_valid (i_resp_valid),
      .imem_resp_rdata (i_resp_rdata),
      .dmem_req_valid  (d_req_valid),
      .dmem_req_ready  (d_req_ready),
      .dmem_req_addr   (dmem_addr),
      .dmem_req_we     (d_req_we),
      .dmem_req_be     (dmem_be),
      .dmem_req_wdata  (dmem_wdata),
      .dmem_resp_valid (d_resp_valid),
      .dmem_resp_rdata (d_resp_rdata),
      .halted, .trapped, .trap_cause,
      .ret_valid, .ret_trap, .ret_pc, .ret_insn, .ret_rd, .ret_rd_wdata, .ret_next_pc,
      .ret_mem_addr, .ret_mem_rmask, .ret_mem_wmask, .ret_mem_wdata,
      .dbg_pc, .stall_load_use, .flush_redirect, .stall_fetch, .stall_data
    );

    // Data requests outside RAM are answered here, without waiting. The
    // address cannot change before the response, so sel_ram can steer both.
    logic        ram_req_valid, ram_req_ready, ram_resp_valid;
    logic [31:0] ram_resp_rdata;
    assign ram_req_valid = d_req_valid && sel_ram;
    assign d_req_ready   = sel_ram ? ram_req_ready  : 1'b1;
    assign d_resp_valid  = sel_ram ? ram_resp_valid : d_req_valid;
    assign d_resp_rdata  = sel_ram ? ram_resp_rdata : 32'h0;

    assign imem_re = i_req_valid && i_req_ready;
    assign dmem_re = d_req_valid && d_req_ready && !d_req_we;
    assign dmem_we = d_req_valid && d_req_ready && d_req_we;

    assign ext_i_req_valid = i_req_valid;
    assign ext_i_req_addr  = imem_addr;
    assign ext_d_req_valid = ram_req_valid;
    assign ext_d_req_addr  = dmem_addr;
    assign ext_d_req_we    = d_req_we;
    assign ext_d_req_be    = dmem_be;
    assign ext_d_req_wdata = dmem_wdata;

    if (EXT_MEM != 0) begin : g_mem
      assign i_req_ready    = ext_i_req_ready;
      assign i_resp_valid   = ext_i_resp_valid;
      assign i_resp_rdata   = ext_i_resp_rdata;
      assign ram_req_ready  = ext_d_req_ready;
      assign ram_resp_valid = ext_d_resp_valid;
      assign ram_resp_rdata = ext_d_resp_rdata;
    end else begin : g_mem
      cf_mem_resp #(.LATENCY(MEM_LATENCY)) u_i_resp (
        .clk, .rst,
        .req_valid (i_req_valid), .req_ready (i_req_ready),
        .resp_valid(i_resp_valid), .resp_rdata(i_resp_rdata),
        .mem_rdata (imem_rdata)
      );
      cf_mem_resp #(.LATENCY(MEM_LATENCY)) u_d_resp (
        .clk, .rst,
        .req_valid (ram_req_valid), .req_ready (ram_req_ready),
        .resp_valid(ram_resp_valid), .resp_rdata(ram_resp_rdata),
        .mem_rdata (ram_rdata)
      );
    end
  end else begin : g_core
    logic [31:0] dmem_rdata;
    assign dmem_rdata = sel_ram ? ram_rdata : 32'h0;
    assign imem_re    = !halted;

    cf_core_sc u_core (
      .clk, .rst,
      .imem_addr, .imem_rdata,
      .dmem_addr, .dmem_re, .dmem_we, .dmem_be, .dmem_wdata, .dmem_rdata,
      .halted, .trapped, .trap_cause,
      .ret_valid, .ret_trap, .ret_pc, .ret_insn, .ret_rd, .ret_rd_wdata, .ret_next_pc,
      .ret_mem_addr, .ret_mem_rmask, .ret_mem_wmask, .ret_mem_wdata,
      .stall_load_use, .flush_redirect
    );

    assign dbg_pc      = imem_addr;
    assign stall_fetch = 1'b0;
    assign stall_data  = 1'b0;

    assign {ext_i_req_valid, ext_i_req_addr} = '0;
    assign {ext_d_req_valid, ext_d_req_addr, ext_d_req_we, ext_d_req_be, ext_d_req_wdata} = '0;
  end

  // With EXT_MEM = 1 this copy still takes stores, but nothing reads it.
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

  assign console_valid = dmem_we && sel_console && dmem_be[0];
  assign console_data  = dmem_wdata[7:0];

`ifndef SYNTHESIS
  // Bus sanity checks (simulation only). The pipelined core may fetch a few
  // words past the end of a program before a halt reaches EX, so the fetch
  // check allows anything inside RAM.
  always_ff @(posedge clk) begin
    if (!rst) begin
      if ((dmem_re || dmem_we) && !sel_ram && !sel_console)
        $error("CoreForge: access to unmapped address 0x%08h", dmem_addr);
      if (imem_re && imem_addr >= MEM_BYTES)
        $error("CoreForge: fetch outside RAM at 0x%08h", imem_addr);
    end
  end
`endif

endmodule
