// -----------------------------------------------------------------------------
// CoreForge: memory responder (simulation)
//
// Puts the ready/valid handshake of one core port in front of cf_mem, which
// itself answers combinationally. One request at a time.
//
//   accept : the request is accepted this cycle. The SoC does the access
//            (and any store) on this cycle, and the read data is captured
//            to be handed over with the response.
//   LATENCY: cycles from acceptance to response. 0 answers in the same cycle,
//            which reproduces the old combinational timing exactly.
//
// The testbench can slow it down further, cycle by cycle:
//   accept_en = 0 holds req_ready low, so a request has to wait
//   resp_en   = 0 holds back a response that is due
// Tie both high for a plain fixed-latency memory.
// -----------------------------------------------------------------------------
module cf_mem_resp #(
  parameter int LATENCY = 0
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        accept_en,
  input  logic        resp_en,

  input  logic        req_valid,
  output logic        req_ready,
  output logic        resp_valid,
  input  logic        resp_ready,
  output logic [31:0] resp_rdata,

  output logic        accept,
  input  logic [31:0] mem_rdata    // cf_mem's combinational read at the request address
);

  localparam int CW = 8;

  logic          busy;    // accepted, response not yet taken
  logic [CW-1:0] count;   // cycles left before the response is due
  logic [31:0]   held;

  logic now;   // zero-latency response in the cycle of acceptance
  assign req_ready  = !busy && accept_en;
  assign accept     = req_valid && req_ready;
  assign now        = (LATENCY == 0) && accept && resp_en;
  assign resp_valid = busy ? (count == '0 && resp_en) : now;
  // Read data is only defined while resp_valid is high. At any other time
  // it reads as a marker value, so a core that uses data too early gets
  // visibly wrong results instead of lucky right ones.
  assign resp_rdata = !resp_valid ? 32'hDEAD_BEEF : (busy ? held : mem_rdata);

  always_ff @(posedge clk) begin
    if (rst) begin
      busy  <= 1'b0;
      count <= '0;
      held  <= '0;
    end else if (busy) begin
      if (count != '0)
        count <= count - 1'b1;
      else if (resp_valid && resp_ready)
        busy <= 1'b0;
    end else if (accept && !(now && resp_ready)) begin
      busy  <= 1'b1;
      held  <= mem_rdata;
      count <= (LATENCY == 0) ? '0 : CW'(LATENCY - 1);
    end
  end

endmodule
