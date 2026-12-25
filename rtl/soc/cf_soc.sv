// -----------------------------------------------------------------------------
// CoreForge: simulation SoC
//
// Wraps either core with the memory model and console register.
//   PIPELINED = 0 : cf_core_sc   (milestone 1, single-cycle)
//   PIPELINED = 1 : cf_core_pipe (milestone 2, five-stage pipeline)
//
// The single-cycle core always reads cf_mem directly. The pipeline reaches RAM
// over ready/valid ports, with these options:
//   ICACHE_BYTES, DCACHE_BYTES : cache sizes, 0 = no cache
//   LINE_BYTES, WRITE_BACK     : line size of both caches, data cache policy
//   SHARED_PORT = 1 : both sides share one memory port through cf_mem_arbiter
//   EXT_MEM = 0     : cf_mem answers, through cf_mem_resp and its MEM_LATENCY
//   EXT_MEM = 1     : a Python model answers, on the ext_* ports. With
//                     SHARED_PORT everything arrives on the ext_d_* side.
// The console is not RAM. It is never cached and answers in the same cycle.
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
  parameter int    ICACHE_BYTES = 0,
  parameter int    DCACHE_BYTES = 0,
  parameter int    LINE_BYTES   = 16,
  parameter int    WRITE_BACK   = 0,
  parameter int    SHARED_PORT  = 0,
  parameter int    EXT_MEM      = 0,
  parameter int    MEM_LATENCY  = 0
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
  output logic [2:0]  ext_i_req_len,
  output logic        ext_d_req_valid,
  output logic [31:0] ext_d_req_addr,
  output logic [2:0]  ext_d_req_len,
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
  output logic        stall_data,
  output logic [14:0] events          // one bit per countable event, see below
);

  localparam logic [31:0] CONSOLE_ADDR = 32'h1000_0000;

  // What each core does on its two ports. imem_re, dmem_re and dmem_we are high
  // for one cycle per access.
  logic [31:0] imem_addr, dmem_addr, dmem_wdata;
  logic        imem_re, dmem_re, dmem_we;
  logic [3:0]  dmem_be;

  logic sel_ram, sel_console;
  assign sel_ram     = (dmem_addr < MEM_BYTES);
  assign sel_console = ({dmem_addr[31:2], 2'b00} == CONSOLE_ADDR);

  assign console_valid = dmem_we && sel_console && dmem_be[0];
  assign console_data  = dmem_wdata[7:0];

  // cf_mem ports
  logic [31:0] mem_i_addr, mem_d_addr, mem_d_wdata;
  logic        mem_d_we;
  logic [3:0]  mem_d_be;
  /* verilator lint_off UNUSEDSIGNAL */  // unused when EXT_MEM = 1
  logic [31:0] mem_i_rdata, mem_d_rdata;
  /* verilator lint_on UNUSEDSIGNAL */

  cf_mem #(.BYTES(MEM_BYTES), .INIT_HEX(INIT_HEX)) u_mem (
    .clk,
    .i_addr  (mem_i_addr),
    .i_rdata (mem_i_rdata),
    .d_addr  (mem_d_addr),
    .d_we    (mem_d_we),
    .d_be    (mem_d_be),
    .d_wdata (mem_d_wdata),
    .d_rdata (mem_d_rdata)
  );

  // Countable events, in the order the testbench decodes them.
  logic ev_i_hit, ev_i_miss, ev_i_refill;
  logic ev_load_hit, ev_load_miss, ev_store_hit, ev_store_miss, ev_writeback;
  logic ev_mem_write, ev_i_wait, ev_d_wait;
  assign events = {ev_d_wait, ev_i_wait, ev_mem_write,
                   ev_writeback, ev_store_miss, ev_store_hit, ev_load_miss, ev_load_hit,
                   ev_i_refill, ev_i_miss, ev_i_hit,
                   stall_data, stall_fetch, flush_redirect, stall_load_use};

  if (PIPELINED != 0) begin : g_core
    // Three hops on each side: core (c), below the cache (m), final port (p).
    logic        ci_valid, ci_ready, ci_resp;
    logic        mi_valid, mi_ready, mi_resp;
    logic        pi_valid;
    logic [31:0] ci_rdata, mi_addr, mi_rdata, pi_addr;
    logic [2:0]  mi_len, pi_len;
    /* verilator lint_off UNUSEDSIGNAL */  // idle when SHARED_PORT = 1
    logic        pi_ready, pi_resp;
    logic [31:0] pi_rdata;
    /* verilator lint_on UNUSEDSIGNAL */

    logic        cd_valid, cd_ready, cd_we, cd_resp;
    logic        rd_valid, rd_ready, rd_resp;     // the part of cd that is RAM
    logic        md_valid, md_ready, md_we, md_resp;
    logic        pd_valid, pd_ready, pd_we, pd_resp;
    logic [31:0] cd_rdata, rd_rdata, md_addr, md_wdata, pd_addr, pd_wdata, pd_rdata;
    logic [2:0]  md_len, pd_len;
    logic [3:0]  md_be, pd_be;

    cf_core_pipe u_core (
      .clk, .rst,
      .imem_req_valid  (ci_valid),
      .imem_req_ready  (ci_ready),
      .imem_req_addr   (imem_addr),
      .imem_resp_valid (ci_resp),
      .imem_resp_rdata (ci_rdata),
      .dmem_req_valid  (cd_valid),
      .dmem_req_ready  (cd_ready),
      .dmem_req_addr   (dmem_addr),
      .dmem_req_we     (cd_we),
      .dmem_req_be     (dmem_be),
      .dmem_req_wdata  (dmem_wdata),
      .dmem_resp_valid (cd_resp),
      .dmem_resp_rdata (cd_rdata),
      .halted, .trapped, .trap_cause,
      .ret_valid, .ret_trap, .ret_pc, .ret_insn, .ret_rd, .ret_rd_wdata, .ret_next_pc,
      .ret_mem_addr, .ret_mem_rmask, .ret_mem_wmask, .ret_mem_wdata,
      .dbg_pc, .stall_load_use, .flush_redirect, .stall_fetch, .stall_data
    );

    assign imem_re = ci_valid && ci_ready;
    assign dmem_re = cd_valid && cd_ready && !cd_we;
    assign dmem_we = cd_valid && cd_ready && cd_we;

    // Data requests outside RAM are answered here, without waiting. The
    // address cannot change before the response, so sel_ram can steer both.
    assign rd_valid = cd_valid && sel_ram;
    assign cd_ready = sel_ram ? rd_ready : 1'b1;
    assign cd_resp  = sel_ram ? rd_resp  : cd_valid;
    assign cd_rdata = sel_ram ? rd_rdata : 32'h0;

    // --- instruction cache ---
    if (ICACHE_BYTES != 0) begin : g_icache
      cf_icache #(.BYTES(ICACHE_BYTES), .LINE_BYTES(LINE_BYTES)) u_icache (
        .clk, .rst,
        .req_valid(ci_valid), .req_ready(ci_ready), .req_addr(imem_addr),
        .resp_valid(ci_resp), .resp_rdata(ci_rdata),
        .mem_req_valid(mi_valid), .mem_req_ready(mi_ready), .mem_req_addr(mi_addr),
        .mem_req_len(mi_len), .mem_resp_valid(mi_resp), .mem_resp_rdata(mi_rdata),
        .ev_hit(ev_i_hit), .ev_miss(ev_i_miss), .ev_refill(ev_i_refill)
      );
    end else begin : g_icache
      assign {mi_valid, mi_addr, mi_len} = {ci_valid, imem_addr, 3'd0};
      assign {ci_ready, ci_resp, ci_rdata} = {mi_ready, mi_resp, mi_rdata};
      assign {ev_i_hit, ev_i_miss, ev_i_refill} = '0;
    end

    // --- data cache ---
    if (DCACHE_BYTES != 0) begin : g_dcache
      cf_dcache #(.BYTES(DCACHE_BYTES), .LINE_BYTES(LINE_BYTES), .WRITE_BACK(WRITE_BACK)) u_dcache (
        .clk, .rst,
        .req_valid(rd_valid), .req_ready(rd_ready), .req_addr(dmem_addr),
        .req_we(cd_we), .req_be(dmem_be), .req_wdata(dmem_wdata),
        .resp_valid(rd_resp), .resp_rdata(rd_rdata),
        .mem_req_valid(md_valid), .mem_req_ready(md_ready), .mem_req_addr(md_addr),
        .mem_req_len(md_len), .mem_req_we(md_we), .mem_req_be(md_be), .mem_req_wdata(md_wdata),
        .mem_resp_valid(md_resp), .mem_resp_rdata(pd_rdata),
        .ev_load_hit, .ev_load_miss, .ev_store_hit, .ev_store_miss, .ev_mem_write, .ev_writeback
      );
    end else begin : g_dcache
      assign {md_valid, md_addr, md_len} = {rd_valid, dmem_addr, 3'd0};
      assign {md_we, md_be, md_wdata}    = {cd_we, dmem_be, dmem_wdata};
      assign {rd_ready, rd_resp, rd_rdata} = {md_ready, md_resp, pd_rdata};
      assign {ev_load_hit, ev_load_miss, ev_store_hit, ev_store_miss, ev_writeback} = '0;
      assign ev_mem_write = md_valid && md_ready && md_we;
    end

    // --- one memory port or two ---
    if (SHARED_PORT != 0) begin : g_port
      cf_mem_arbiter u_arb (
        .clk, .rst,
        .i_req_valid(mi_valid), .i_req_ready(mi_ready), .i_req_addr(mi_addr),
        .i_req_len(mi_len), .i_resp_valid(mi_resp),
        .d_req_valid(md_valid), .d_req_ready(md_ready), .d_req_addr(md_addr),
        .d_req_len(md_len), .d_req_we(md_we), .d_req_be(md_be), .d_req_wdata(md_wdata),
        .d_resp_valid(md_resp),
        .m_req_valid(pd_valid), .m_req_ready(pd_ready), .m_req_addr(pd_addr),
        .m_req_len(pd_len), .m_req_we(pd_we), .m_req_be(pd_be), .m_req_wdata(pd_wdata),
        .m_resp_valid(pd_resp),
        .ev_i_wait, .ev_d_wait
      );
      assign {pi_valid, pi_addr, pi_len} = '0;
      assign mi_rdata = pd_rdata;
    end else begin : g_port
      assign {pi_valid, pi_addr, pi_len} = {mi_valid, mi_addr, mi_len};
      assign {mi_ready, mi_resp, mi_rdata} = {pi_ready, pi_resp, pi_rdata};
      assign {pd_valid, pd_addr, pd_len} = {md_valid, md_addr, md_len};
      assign {pd_we, pd_be, pd_wdata}    = {md_we, md_be, md_wdata};
      assign {md_ready, md_resp}         = {pd_ready, pd_resp};
      assign {ev_i_wait, ev_d_wait}      = '0;
    end

    // --- what answers ---
    assign {ext_i_req_valid, ext_i_req_addr, ext_i_req_len} = {pi_valid, pi_addr, pi_len};
    assign {ext_d_req_valid, ext_d_req_addr, ext_d_req_len} = {pd_valid, pd_addr, pd_len};
    assign {ext_d_req_we, ext_d_req_be, ext_d_req_wdata}    = {pd_we, pd_be, pd_wdata};
    assign {mem_d_be, mem_d_wdata} = {pd_be, pd_wdata};

    if (EXT_MEM != 0) begin : g_mem
      assign {pi_ready, pi_resp, pd_ready, pd_resp} =
             {ext_i_req_ready, ext_i_resp_valid, ext_d_req_ready, ext_d_resp_valid};
      assign pi_rdata = ext_i_resp_rdata;
      assign pd_rdata = ext_d_resp_rdata;
      assign {mem_i_addr, mem_d_addr, mem_d_we} = '0;
    end else begin : g_mem
      /* verilator lint_off PINCONNECTEMPTY */
      cf_mem_resp #(.LATENCY(MEM_LATENCY)) u_i_resp (
        .clk, .rst,
        .req_valid(pi_valid), .req_ready(pi_ready), .req_addr(pi_addr), .req_len(pi_len),
        .req_we(1'b0), .resp_valid(pi_resp), .mem_addr(mem_i_addr), .mem_we()
      );
      /* verilator lint_on PINCONNECTEMPTY */
      cf_mem_resp #(.LATENCY(MEM_LATENCY)) u_d_resp (
        .clk, .rst,
        .req_valid(pd_valid), .req_ready(pd_ready), .req_addr(pd_addr), .req_len(pd_len),
        .req_we(pd_we), .resp_valid(pd_resp), .mem_addr(mem_d_addr), .mem_we(mem_d_we)
      );
      assign pi_rdata = mem_i_rdata;
      assign pd_rdata = mem_d_rdata;
    end
  end else begin : g_core
    logic [31:0] dmem_rdata;
    assign dmem_rdata = sel_ram ? mem_d_rdata : 32'h0;
    assign imem_re    = !halted;

    cf_core_sc u_core (
      .clk, .rst,
      .imem_addr, .imem_rdata(mem_i_rdata),
      .dmem_addr, .dmem_re, .dmem_we, .dmem_be, .dmem_wdata, .dmem_rdata,
      .halted, .trapped, .trap_cause,
      .ret_valid, .ret_trap, .ret_pc, .ret_insn, .ret_rd, .ret_rd_wdata, .ret_next_pc,
      .ret_mem_addr, .ret_mem_rmask, .ret_mem_wmask, .ret_mem_wdata,
      .stall_load_use, .flush_redirect
    );

    assign mem_i_addr = imem_addr;
    assign {mem_d_addr, mem_d_be, mem_d_wdata} = {dmem_addr, dmem_be, dmem_wdata};
    assign mem_d_we   = dmem_we && sel_ram;

    assign dbg_pc = imem_addr;
    assign {stall_fetch, stall_data} = '0;
    assign {ev_i_hit, ev_i_miss, ev_i_refill, ev_i_wait, ev_d_wait} = '0;
    assign {ev_load_hit, ev_load_miss, ev_store_hit, ev_store_miss, ev_writeback} = '0;
    assign ev_mem_write = mem_d_we;

    assign {ext_i_req_valid, ext_i_req_addr, ext_i_req_len} = '0;
    assign {ext_d_req_valid, ext_d_req_addr, ext_d_req_len, ext_d_req_we, ext_d_req_be, ext_d_req_wdata} = '0;
  end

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
