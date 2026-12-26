// -----------------------------------------------------------------------------
// CoreForge: direct-mapped, read-only instruction cache
//
// Hit: answered in the same cycle. Miss: the request stays unaccepted while one
// burst refills the line, then the lookup hits. The core keeps its address
// still until then, so nothing is latched here. A miss costs the time to the
// last word plus one cycle.
// -----------------------------------------------------------------------------
module cf_icache #(
  parameter int BYTES      = 1024,
  parameter int LINE_BYTES = 16
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        req_valid,
  output logic        req_ready,
  /* verilator lint_off UNUSEDSIGNAL */  // addr[1:0] is always 0
  input  logic [31:0] req_addr,
  /* verilator lint_on UNUSEDSIGNAL */
  output logic        resp_valid,
  output logic [31:0] resp_rdata,

  output logic        mem_req_valid,
  input  logic        mem_req_ready,
  output logic [31:0] mem_req_addr,
  output logic [2:0]  mem_req_len,     // words in the burst - 1
  input  logic        mem_resp_valid,  // once per word
  input  logic [31:0] mem_resp_rdata,

  output logic        ev_hit,
  output logic        ev_miss,
  output logic        ev_refill        // high every cycle a miss is waiting
);

  localparam int LINES = BYTES / LINE_BYTES;
  localparam int WORDS = LINE_BYTES / 4;
  localparam int WW    = $clog2(WORDS);
  localparam int IW    = $clog2(LINES);
  localparam int TW    = 32 - IW - WW - 2;

  logic [LINES-1:0] valid;
  logic [TW-1:0]    tags [LINES];
  logic [31:0]      data [LINES*WORDS];

  logic [TW-1:0] tag;
  logic [IW-1:0] idx;
  logic [WW-1:0] word;
  assign {tag, idx, word} = req_addr[31:2];

  logic          hit;
  logic          refilling;            // burst accepted, words still to come
  logic [WW-1:0] beat;
  assign hit = valid[idx] && (tags[idx] == tag);

  assign req_ready  = hit;
  assign resp_valid = req_valid && hit;
  assign resp_rdata = data[{idx, word}];

  assign mem_req_valid = req_valid && !hit && !refilling;
  assign mem_req_addr  = {tag, idx, {(WW+2){1'b0}}};
  assign mem_req_len   = 3'(WORDS - 1);

  logic mem_accept;
  assign mem_accept = mem_req_valid && mem_req_ready;

  logic missed;                        // the waiting request had to refill
  assign ev_hit    = resp_valid && !missed;
  assign ev_miss   = resp_valid && missed;
  assign ev_refill = req_valid && !hit;

  always_ff @(posedge clk) begin
    if (rst) begin
      valid     <= '0;
      refilling <= 1'b0;
      beat      <= '0;
      missed    <= 1'b0;
    end else begin
      if (mem_accept) begin
        refilling  <= 1'b1;
        missed     <= 1'b1;
        valid[idx] <= 1'b0;
      end else if (resp_valid) begin
        missed <= 1'b0;
      end

      if (mem_resp_valid) begin
        data[{idx, beat}] <= mem_resp_rdata;
        beat <= beat + 1'b1;
        if (beat == WW'(WORDS - 1)) begin
          valid[idx] <= 1'b1;
          tags[idx]  <= tag;
          refilling  <= 1'b0;
        end
      end
    end
  end

endmodule
