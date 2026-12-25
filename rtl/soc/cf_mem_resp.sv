// -----------------------------------------------------------------------------
// CoreForge: ready/valid front end for one cf_mem port
//
// Accepts one request at a time and answers LATENCY cycles later. LATENCY = 0
// answers in the cycle the request is presented. The access itself happens on
// acceptance; only the response is delayed.
// -----------------------------------------------------------------------------
module cf_mem_resp #(
  parameter int LATENCY = 0
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        req_valid,
  output logic        req_ready,
  output logic        resp_valid,
  output logic [31:0] resp_rdata,

  input  logic [31:0] mem_rdata    // read combinationally from cf_mem
);

  logic accept;
  assign accept = req_valid && req_ready;

  if (LATENCY == 0) begin : g_comb
    assign req_ready  = 1'b1;
    assign resp_valid = accept;
    assign resp_rdata = mem_rdata;
    logic unused;
    assign unused = &{1'b0, clk, rst};
  end else begin : g_delay
    localparam int CW = $clog2(LATENCY + 1);
    logic [CW-1:0] left;           // cycles until the response, 0 = idle
    logic [31:0]   rdata;

    assign req_ready  = (left == 0);
    assign resp_valid = (left == 1);
    assign resp_rdata = rdata;

    always_ff @(posedge clk) begin
      if (rst) begin
        left <= '0;
      end else if (accept) begin
        left  <= CW'(LATENCY);
        rdata <= mem_rdata;
      end else if (left != 0) begin
        left <= left - 1'b1;
      end
    end
  end

endmodule
