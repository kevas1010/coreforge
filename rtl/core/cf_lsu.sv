// -----------------------------------------------------------------------------
// CoreForge: load/store unit (combinational)
//
// The data memory is 32 bits wide and word-addressed with byte enables.
// Stores: replicate the store data across byte lanes and pick byte enables.
// Loads:  select the addressed byte/half from the read word and extend it.
// Also detects misaligned accesses (RV32I lets an implementation trap on them;
// CoreForge milestone 1 does, see docs/ARCHITECTURE.md).
// -----------------------------------------------------------------------------
module cf_lsu (
  input  logic [2:0]  funct3,      // width / signedness from the instruction
  /* verilator lint_off UNUSEDSIGNAL */  // only addr[1:0] picks the byte lane
  input  logic [31:0] addr,        // effective byte address
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic [31:0] store_data,  // rs2
  input  logic [31:0] mem_rdata,   // aligned word read from memory

  output logic [3:0]  byte_en,     // store byte lanes
  output logic [31:0] mem_wdata,   // lane-replicated store data
  output logic [31:0] load_data,   // extended load result
  output logic        misaligned
);

  logic [1:0]  off;
  logic [7:0]  byte_sel;
  logic [15:0] half_sel;

  assign off = addr[1:0];

  // --- alignment check (same for loads and stores) ---------------------------
  always_comb begin
    case (funct3[1:0])
      2'b00:   misaligned = 1'b0;            // byte
      2'b01:   misaligned = off[0];          // half: must be 2-byte aligned
      default: misaligned = (off != 2'b00);  // word: must be 4-byte aligned
    endcase
  end

  // --- store path ------------------------------------------------------------
  always_comb begin
    case (funct3[1:0])
      2'b00: begin                                   // SB
        byte_en   = 4'b0001 << off;
        mem_wdata = {4{store_data[7:0]}};
      end
      2'b01: begin                                   // SH
        byte_en   = off[1] ? 4'b1100 : 4'b0011;
        mem_wdata = {2{store_data[15:0]}};
      end
      default: begin                                 // SW
        byte_en   = 4'b1111;
        mem_wdata = store_data;
      end
    endcase
  end

  // --- load path -------------------------------------------------------------
  always_comb begin
    case (off)
      2'b00:   byte_sel = mem_rdata[7:0];
      2'b01:   byte_sel = mem_rdata[15:8];
      2'b10:   byte_sel = mem_rdata[23:16];
      default: byte_sel = mem_rdata[31:24];
    endcase
    half_sel = off[1] ? mem_rdata[31:16] : mem_rdata[15:0];

    case (funct3)
      3'b000:  load_data = {{24{byte_sel[7]}},  byte_sel};   // LB
      3'b001:  load_data = {{16{half_sel[15]}}, half_sel};   // LH
      3'b100:  load_data = {24'b0, byte_sel};                // LBU
      3'b101:  load_data = {16'b0, half_sel};                // LHU
      default: load_data = mem_rdata;                        // LW
    endcase
  end

endmodule
