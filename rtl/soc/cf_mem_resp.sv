// -----------------------------------------------------------------------------
// CoreForge: ready/valid front end for one cf_mem port
//
// One request at a time. The first word comes LATENCY cycles after acceptance
// (0 = the same cycle), then one word per cycle. A write takes its words in the
// cycles from acceptance on and answers once, LATENCY cycles after the last.
// -----------------------------------------------------------------------------
module cf_mem_resp #(
  parameter int LATENCY = 0
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        req_valid,
  output logic        req_ready,
  input  logic [31:0] req_addr,
  input  logic [2:0]  req_len,         // words - 1
  input  logic        req_we,
  output logic        resp_valid,

  output logic [31:0] mem_addr,
  output logic        mem_we
);

  localparam int TW = $clog2(LATENCY + 8) + 1;

  logic          active;               // accepted in an earlier cycle
  logic [TW-1:0] t_q, t;               // cycles since acceptance
  logic [31:0]   addr_q, addr;
  logic [2:0]    len_q, len;
  logic          we_q, we;

  // The request itself in the first cycle, the saved copy after that.
  assign t    = active ? t_q    : '0;
  assign addr = active ? addr_q : req_addr;
  assign len  = active ? len_q  : req_len;
  assign we   = active ? we_q   : req_we;

  logic          running;
  logic [TW-1:0] t_last, word;
  assign running = active || req_valid;
  assign t_last  = TW'(LATENCY) + TW'(len);
  assign word    = we ? t : t - TW'(LATENCY);

  assign req_ready  = !active;
  assign resp_valid = running && (we ? (t == t_last) : (t + 1'b1 > TW'(LATENCY)));
  assign mem_addr   = addr + 32'({word, 2'b00});
  assign mem_we     = running && we && (t <= TW'(len));

  always_ff @(posedge clk) begin
    if (rst) begin
      active <= 1'b0;
    end else begin
      active <= running && (t != t_last);
      t_q    <= t + 1'b1;
      addr_q <= addr;
      len_q  <= len;
      we_q   <= we;
    end
  end

endmodule
