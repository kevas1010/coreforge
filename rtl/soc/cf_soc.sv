// -----------------------------------------------------------------------------
// CoreForge: simulation SoC
//
// Wraps either core with the memory model and console register.
//   PIPELINED = 0 : cf_core_sc   (milestone 1, single-cycle)
//   PIPELINED = 1 : cf_core_pipe (milestone 2, five-stage pipeline)
//
// The pipeline talks to memory through a ready/valid handshake, with one
// cf_mem_resp responder per port. MEM_LATENCY sets the responder latency
// (0 = same cycle, the old timing). The *_accept_en and *_resp_en inputs let
// the testbench add random delays on top; tie them high otherwise. The
// single-cycle core stays wired straight to cf_mem and ignores them.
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
  parameter int    MEM_LATENCY = 0,
  parameter string INIT_HEX  = ""
) (
  input  logic        clk,
  input  logic        rst,

  // memory delay controls for the pipeline (see cf_mem_resp)
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic        imem_accept_en,
  input  logic        imem_resp_en,
  input  logic        dmem_accept_en,
  input  logic        dmem_resp_en,
  /* verilator lint_on UNUSEDSIGNAL */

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

  // debug / performance
  output logic [31:0] dbg_pc,
  output logic        stall_load_use,
  output logic        flush_redirect,
  output logic        stall_fetch,
  output logic        stall_mem,

  // memory activity, for the testbench's DRAM timing model
  output logic        dbg_imem_accept,   // a fetch request was accepted this cycle
  output logic        dbg_imem_resp,     // a fetch response was taken this cycle
  output logic        dbg_dmem_accept,   // a load or store request was accepted this cycle
  output logic        dbg_dmem_resp,     // a load or store response was taken this cycle
  output logic        dbg_dmem_io        // the accepted data request is to the console, not RAM
);

  localparam logic [31:0] CONSOLE_ADDR = 32'h1000_0000;

  logic [31:0] imem_addr, imem_rdata, i_mem_rdata;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata, d_mem_rdata, ram_rdata;
  logic        dmem_we;
  logic [3:0]  dmem_be;
  logic        i_access;   // an instruction fetch happens this cycle
  logic        d_access;   // a load or store happens this cycle
  logic        i_resp, d_resp;  // a response is taken this cycle

  // --- address decode --------------------------------------------------------
  logic sel_ram, sel_console;
  assign sel_ram     = (dmem_addr < MEM_BYTES);
  assign sel_console = ({dmem_addr[31:2], 2'b00} == CONSOLE_ADDR);
  assign d_mem_rdata = sel_ram ? ram_rdata : 32'h0;

  if (PIPELINED != 0) begin : g_core
    logic imem_req_valid, imem_req_ready, imem_resp_valid, imem_resp_ready;
    logic dmem_req_valid, dmem_req_ready, dmem_resp_valid, dmem_resp_ready;

    cf_core_pipe u_core (
      .clk, .rst,
      .imem_req_valid, .imem_req_ready, .imem_addr,
      .imem_resp_valid, .imem_resp_ready, .imem_rdata,
      .dmem_req_valid, .dmem_req_ready, .dmem_addr, .dmem_we, .dmem_be, .dmem_wdata,
      .dmem_resp_valid, .dmem_resp_ready, .dmem_rdata,
      .halted, .trapped, .trap_cause,
      .ret_valid, .ret_trap, .ret_pc, .ret_insn, .ret_rd, .ret_rd_wdata, .ret_next_pc,
      .ret_mem_addr, .ret_mem_rmask, .ret_mem_wmask, .ret_mem_wdata,
      .dbg_pc, .stall_load_use, .flush_redirect, .stall_fetch, .stall_mem
    );

    cf_mem_resp #(.LATENCY(MEM_LATENCY)) u_iresp (
      .clk, .rst,
      .accept_en  (imem_accept_en),
      .resp_en    (imem_resp_en),
      .req_valid  (imem_req_valid),
      .req_ready  (imem_req_ready),
      .resp_valid (imem_resp_valid),
      .resp_ready (imem_resp_ready),
      .resp_rdata (imem_rdata),
      .accept     (i_access),
      .mem_rdata  (i_mem_rdata)
    );

    cf_mem_resp #(.LATENCY(MEM_LATENCY)) u_dresp (
      .clk, .rst,
      .accept_en  (dmem_accept_en),
      .resp_en    (dmem_resp_en),
      .req_valid  (dmem_req_valid),
      .req_ready  (dmem_req_ready),
      .resp_valid (dmem_resp_valid),
      .resp_ready (dmem_resp_ready),
      .resp_rdata (dmem_rdata),
      .accept     (d_access),
      .mem_rdata  (d_mem_rdata)
    );

    assign i_resp = imem_resp_valid && imem_resp_ready;
    assign d_resp = dmem_resp_valid && dmem_resp_ready;
  end else begin : g_core
    logic dmem_re, dmem_we_strobe;

    cf_core_sc u_core (
      .clk, .rst,
      .imem_addr, .imem_rdata,
      .dmem_addr, .dmem_re, .dmem_we(dmem_we_strobe), .dmem_be, .dmem_wdata, .dmem_rdata,
      .halted, .trapped, .trap_cause,
      .ret_valid, .ret_trap, .ret_pc, .ret_insn, .ret_rd, .ret_rd_wdata, .ret_next_pc,
      .ret_mem_addr, .ret_mem_rmask, .ret_mem_wmask, .ret_mem_wdata,
      .stall_load_use, .flush_redirect, .stall_fetch, .stall_mem
    );

    assign imem_rdata = i_mem_rdata;
    assign dmem_rdata = d_mem_rdata;
    assign dmem_we    = dmem_we_strobe;
    assign i_access   = !halted;
    assign d_access   = dmem_re || dmem_we_strobe;
    assign i_resp     = i_access;
    assign d_resp     = d_access;
    assign dbg_pc     = imem_addr;
  end

  cf_mem #(.BYTES(MEM_BYTES), .INIT_HEX(INIT_HEX)) u_mem (
    .clk,
    .i_addr  (imem_addr),
    .i_rdata (i_mem_rdata),
    .d_addr  (dmem_addr),
    .d_we    (d_access && dmem_we && sel_ram),
    .d_be    (dmem_be),
    .d_wdata (dmem_wdata),
    .d_rdata (ram_rdata)
  );

  assign console_valid = d_access && dmem_we && sel_console && dmem_be[0];

  assign dbg_imem_accept = i_access;
  assign dbg_imem_resp   = i_resp;
  assign dbg_dmem_accept = d_access;
  assign dbg_dmem_resp   = d_resp;
  assign dbg_dmem_io     = d_access && !sel_ram;
  assign console_data  = dmem_wdata[7:0];

`ifndef SYNTHESIS
  // Bus sanity checks (simulation only). The pipelined core may fetch a few
  // words past the end of a program before a halt reaches EX, so the fetch
  // check allows anything inside RAM.
  always_ff @(posedge clk) begin
    if (!rst) begin
      if (d_access && !sel_ram && !sel_console)
        $error("CoreForge: access to unmapped address 0x%08h", dmem_addr);
      if (i_access && imem_addr >= MEM_BYTES)
        $error("CoreForge: fetch outside RAM at 0x%08h", imem_addr);
    end
  end
`endif

endmodule
