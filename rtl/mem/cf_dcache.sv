// -----------------------------------------------------------------------------
// CoreForge: direct-mapped data cache
//
//   WRITE_BACK = 0 : write-through, no write-allocate. Every store goes to
//                    memory as one word and also updates the line on a hit.
//   WRITE_BACK = 1 : write-allocate. Stores only change the line and mark it
//                    dirty. A dirty line is written back when it is evicted.
//
// Load hits, and store hits with WRITE_BACK = 1, answer in the same cycle.
// Everything else leaves the core's request unaccepted until it is done, so
// the core holds the address, mask and data and nothing is latched here.
//
// A burst write sends word k on mem_req_wdata in the k-th cycle after the
// request is accepted, and gets one response at the end.
// -----------------------------------------------------------------------------
module cf_dcache #(
  parameter int BYTES      = 1024,
  parameter int LINE_BYTES = 16,
  parameter int WRITE_BACK = 0
) (
  input  logic        clk,
  input  logic        rst,

  input  logic        req_valid,
  output logic        req_ready,
  input  logic [31:0] req_addr,
  input  logic        req_we,
  input  logic [3:0]  req_be,
  input  logic [31:0] req_wdata,
  output logic        resp_valid,
  output logic [31:0] resp_rdata,

  output logic        mem_req_valid,
  input  logic        mem_req_ready,
  output logic [31:0] mem_req_addr,
  output logic [2:0]  mem_req_len,     // words in the burst - 1
  output logic        mem_req_we,
  output logic [3:0]  mem_req_be,
  output logic [31:0] mem_req_wdata,
  input  logic        mem_resp_valid,  // once per word read, once per write
  input  logic [31:0] mem_resp_rdata,

  output logic        ev_load_hit,
  output logic        ev_load_miss,
  output logic        ev_store_hit,
  output logic        ev_store_miss,
  output logic        ev_mem_write,    // one word written to memory
  output logic        ev_writeback     // one dirty line evicted
);

  localparam int LINES = BYTES / LINE_BYTES;
  localparam int WORDS = LINE_BYTES / 4;
  localparam int WW    = $clog2(WORDS);
  localparam int IW    = $clog2(LINES);
  localparam int TW    = 32 - IW - WW - 2;

  logic [LINES-1:0] valid, dirty;
  logic [TW-1:0]    tags [LINES];
  logic [31:0]      data [LINES*WORDS];

  logic [TW-1:0] tag;
  logic [IW-1:0] idx;
  logic [WW-1:0] word;
  assign {tag, idx, word} = req_addr[31:2];

  typedef enum logic [1:0] {IDLE, STORE, EVICT, REFILL} state_e;
  state_e        state, start;         // start: what this request needs next
  logic [WW-1:0] beat;
  logic          hit, through;
  assign hit     = valid[idx] && (tags[idx] == tag);
  assign through = req_we && (WRITE_BACK == 0);

  always_comb begin
    if (!req_valid)                      start = IDLE;
    else if (through)                    start = STORE;
    else if (hit)                        start = IDLE;
    else if (valid[idx] && dirty[idx])   start = EVICT;
    else                                 start = REFILL;
  end

  // --- memory side -----------------------------------------------------------
  logic mem_accept;
  assign mem_req_valid = (state == IDLE) && (start != IDLE);
  assign mem_accept    = mem_req_valid && mem_req_ready;

  logic evicting;                      // the write burst includes this cycle
  assign evicting = (state == IDLE) ? (start == EVICT) : (state == EVICT);

  assign mem_req_we    = (start == STORE) || (start == EVICT);
  assign mem_req_len   = (start == STORE) ? 3'd0 : 3'(WORDS - 1);
  assign mem_req_be    = evicting ? 4'b1111 : req_be;
  assign mem_req_wdata = evicting ? data[{idx, beat}] : req_wdata;
  always_comb begin
    case (start)
      STORE:   mem_req_addr = req_addr;
      EVICT:   mem_req_addr = {tags[idx], idx, {(WW+2){1'b0}}};
      default: mem_req_addr = {tag,       idx, {(WW+2){1'b0}}};
    endcase
  end

  // --- core side -------------------------------------------------------------
  assign resp_valid = req_valid && (through ? mem_resp_valid : hit);
  assign req_ready  = resp_valid;
  assign resp_rdata = data[{idx, word}];

  logic missed;                        // the waiting request had to refill
  assign ev_load_hit   = resp_valid && !req_we && !missed;
  assign ev_load_miss  = resp_valid && !req_we &&  missed;
  assign ev_store_hit  = resp_valid &&  req_we && hit && !missed;
  assign ev_store_miss = resp_valid &&  req_we && !(hit && !missed);

  logic evict_done;                    // all words sent, waiting for the response
  assign ev_writeback  = mem_accept && (start == EVICT);
  assign ev_mem_write  = (mem_accept && mem_req_we) || ((state == EVICT) && !evict_done);

  always_ff @(posedge clk) begin
    if (rst) begin
      valid      <= '0;
      dirty      <= '0;
      state      <= IDLE;
      beat       <= '0;
      missed     <= 1'b0;
      evict_done <= 1'b0;
    end else begin
      if (resp_valid) missed <= 1'b0;

      // A store that has the line updates it when it completes.
      if (resp_valid && req_we && hit) begin
        for (int b = 0; b < 4; b++)
          if (req_be[b]) data[{idx, word}][8*b +: 8] <= req_wdata[8*b +: 8];
        if (!through) dirty[idx] <= 1'b1;
      end

      case (state)
        IDLE: if (mem_accept) begin
          state <= start;
          if (start == STORE && mem_resp_valid) state <= IDLE;
          if (start == EVICT)                   beat  <= beat + 1'b1;
          if (start == REFILL) begin
            missed     <= 1'b1;
            valid[idx] <= 1'b0;
          end
        end
        STORE: if (mem_resp_valid) state <= IDLE;
        EVICT: begin
          if (beat == WW'(WORDS - 1)) evict_done <= 1'b1;
          if (!evict_done) beat <= beat + 1'b1;
          if (mem_resp_valid) begin
            state      <= IDLE;
            dirty[idx] <= 1'b0;
            evict_done <= 1'b0;
          end
        end
        default: ;
      endcase

      // Refill words. The first may come with the acceptance.
      if (mem_resp_valid && (state == REFILL || (state == IDLE && start == REFILL))) begin
        data[{idx, beat}] <= mem_resp_rdata;
        beat <= beat + 1'b1;
        if (beat == WW'(WORDS - 1)) begin
          valid[idx] <= 1'b1;
          tags[idx]  <= tag;
          state      <= IDLE;
        end
      end
    end
  end

endmodule
