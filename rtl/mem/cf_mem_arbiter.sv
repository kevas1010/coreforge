// -----------------------------------------------------------------------------
// CoreForge: shares one memory port between instruction and data requests
//
// One request at a time. Data goes first when both ask, but a request that has
// been shown to memory stays there until it is accepted.
// -----------------------------------------------------------------------------
module cf_mem_arbiter (
  input  logic        clk,
  input  logic        rst,

  input  logic        i_req_valid,
  output logic        i_req_ready,
  input  logic [31:0] i_req_addr,
  input  logic [2:0]  i_req_len,
  output logic        i_resp_valid,

  input  logic        d_req_valid,
  output logic        d_req_ready,
  input  logic [31:0] d_req_addr,
  input  logic [2:0]  d_req_len,
  input  logic        d_req_we,
  input  logic [3:0]  d_req_be,
  input  logic [31:0] d_req_wdata,
  output logic        d_resp_valid,

  output logic        m_req_valid,
  input  logic        m_req_ready,
  output logic [31:0] m_req_addr,
  output logic [2:0]  m_req_len,
  output logic        m_req_we,
  output logic [3:0]  m_req_be,
  output logic [31:0] m_req_wdata,
  input  logic        m_resp_valid,

  output logic        ev_i_wait,       // held up by the other port
  output logic        ev_d_wait
);

  logic       busy;                    // accepted, responses still to come
  logic       locked;                  // shown to memory, not accepted yet
  logic       owner_d, sel_d;
  logic [3:0] left, responses;         // responses to come, including this cycle

  assign sel_d = (busy || locked) ? owner_d : d_req_valid;

  assign m_req_valid = !busy && (sel_d ? d_req_valid : i_req_valid);
  assign m_req_addr  = sel_d ? d_req_addr : i_req_addr;
  assign m_req_len   = sel_d ? d_req_len  : i_req_len;
  assign m_req_we    = sel_d && d_req_we;
  assign m_req_be    = sel_d ? d_req_be : 4'b0000;
  assign m_req_wdata = d_req_wdata;

  assign i_req_ready  = m_req_ready && !busy && !sel_d;
  assign d_req_ready  = m_req_ready && !busy &&  sel_d;
  assign i_resp_valid = m_resp_valid && !sel_d;
  assign d_resp_valid = m_resp_valid &&  sel_d;

  assign ev_i_wait = i_req_valid &&  sel_d;
  assign ev_d_wait = d_req_valid && !sel_d;

  assign responses = busy ? left : (m_req_we ? 4'd1 : 4'(m_req_len) + 4'd1);

  always_ff @(posedge clk) begin
    if (rst) begin
      busy    <= 1'b0;
      locked  <= 1'b0;
      owner_d <= 1'b0;
      left    <= '0;
    end else begin
      owner_d <= sel_d;
      locked  <= m_req_valid && !m_req_ready;
      left    <= responses - 4'(m_resp_valid);
      busy    <= (busy || (m_req_valid && m_req_ready)) && !(m_resp_valid && responses == 4'd1);
    end
  end

endmodule
