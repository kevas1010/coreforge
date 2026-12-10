# CoreForge architecture

This document covers milestone 1, the single-cycle RV32I core. Later milestones (pipeline, FPGA, accelerator) will add sections here as they land. Everything below describes the RTL as it exists in `rtl/`.

Primary reference: The RISC-V Instruction Set Manual, Volume I: Unprivileged ISA, chapter 2 (RV32I Base Integer Instruction Set) and the "RV32/64G Instruction Set Listings" table near the end of the manual. Trap cause numbers come from Volume II (Privileged Architecture), table "Machine cause register (mcause) values". Section numbers drift between manual releases, so look up the chapter titles if a number does not match your copy.

## Scope of milestone 1

The core implements all 40 RV32I instructions. Two behave in a simplified way: FENCE is a no-op, and ECALL/EBREAK halt the core instead of trapping to a handler.

| Group | Instructions |
|---|---|
| Upper immediate | LUI, AUIPC |
| Jumps | JAL, JALR |
| Branches | BEQ, BNE, BLT, BGE, BLTU, BGEU |
| Loads | LB, LH, LW, LBU, LHU |
| Stores | SB, SH, SW |
| Register-immediate | ADDI, SLTI, SLTIU, XORI, ORI, ANDI, SLLI, SRLI, SRAI |
| Register-register | ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND |
| System and ordering | FENCE (no-op), ECALL, EBREAK (both halt) |

Not implemented yet: Zicsr (CSR instructions), Zifencei (FENCE.I), M-mode trap entry (mtvec, mepc, mcause), interrupts, the C, M, and A extensions. Any of those encodings decodes as an illegal instruction.

## Block diagram

```
                +-------------------------------------------------------------+
                |                        cf_core_sc                           |
                |                                                             |
   imem_rdata ->|-- instr --+--> cf_decoder --> control signals               |
                |           |                                                 |
                |           +--> cf_imm_gen --> imm ------------+             |
                |           |                                   |             |
                |           +--> rs1/rs2 addr --> cf_regfile    |             |
                |                                  |      |     |             |
                |                              rs1_val rs2_val  |             |
                |                                  |      |     |             |
                |      pc ---> [opa mux: rs1/pc/0] |      +--[opb mux: rs2/imm]
                |                       |          |            |             |
                |                       +---> cf_alu <----------+             |
                |                               |  alu_y                      |
                |   rs1_val,rs2_val -> cf_branch_unit -> br_taken             |
                |                               |                             |
                |                    alu_y = effective address                |
                |                               v                             |
   dmem_*     <-|---------------------------- cf_lsu ---- load_data           |
   dmem_rdata ->|                                            |                |
                |   wb mux: alu_y / load_data / pc+4 --------+--> rd write    |
                |                                                             |
                |   next-pc logic: pc+4, pc+imm (JAL, taken branch),          |
                |                  (rs1+imm) & ~1 (JALR)                      |
                |   trap detection: illegal, misaligned target, misaligned    |
                |                   load/store  -> halt, no state change      |
   imem_addr  <-|-- pc                                                        |
                +-------------------------------------------------------------+
```

`cf_soc_sc` wraps the core with a memory model (`cf_mem`) and a console register. Only the SoC is simulated as a whole; the core alone is what gets synthesized.

## Files

| File | Purpose |
|---|---|
| `rtl/core/cf_pkg.sv` | Opcodes, ALU op enum, mux-select enums, trap cause values |
| `rtl/core/cf_decoder.sv` | Opcode/funct decode to control signals, illegal-instruction detection |
| `rtl/core/cf_imm_gen.sv` | The five immediate formats (I, S, B, U, J) |
| `rtl/core/cf_regfile.sv` | 31 x 32-bit registers, 2 async read ports, 1 sync write port, x0 hard-wired |
| `rtl/core/cf_alu.sv` | Add, subtract, shifts, compares, logic ops |
| `rtl/core/cf_branch_unit.sv` | Six branch comparisons |
| `rtl/core/cf_lsu.sv` | Byte enables, store lane replication, load extraction and extension, alignment check |
| `rtl/core/cf_core_sc.sv` | Top of the core: wiring, next-PC, trap logic, retirement trace |
| `rtl/soc/cf_mem.sv` | Simulation memory, one array with an instruction port and a data port |
| `rtl/soc/cf_soc_sc.sv` | Core plus memory plus console, address decode, bus sanity checks |

## How one instruction executes

Everything happens between two rising clock edges.

1. `pc` drives `imem_addr`. The memory returns the instruction word combinationally.
2. The decoder looks at `opcode`, `funct3`, `funct7` and produces control signals. The immediate generator builds the sign-extended immediate. The register file reads `rs1` and `rs2` combinationally.
3. Operand A is `rs1`, `pc`, or zero. Operand B is `rs2` or the immediate. The ALU computes one result. For loads and stores that result is the effective address.
4. The branch unit compares `rs1` and `rs2` in parallel with the ALU.
5. Next-PC logic picks `pc + 4`, `pc + imm` (JAL, taken branch), or `(rs1 + imm) & ~1` (JALR).
6. The LSU computes byte enables and lane-replicated store data, and extracts and extends load data from the word the memory returned.
7. Trap logic checks for an illegal instruction, a misaligned jump target, and a misaligned load or store.
8. On the rising edge, if nothing trapped: `pc` takes `next_pc`, the register file writes `rd` (unless `rd` is x0), and memory performs the store.

The critical path is roughly: PC register, memory read, decode, register read, ALU add (address), memory read (load data), LSU extract, write-back mux, register file setup. That is two memory accesses in series in one cycle, which is the main reason single-cycle cores clock slowly.

## Control signals

| Instruction | reg_write | opa_sel | opb_imm | imm_sel | alu_op | wb_sel | mem | next PC |
|---|---|---|---|---|---|---|---|---|
| LUI | 1 | ZERO | 1 | U | ADD | ALU | none | pc+4 |
| AUIPC | 1 | PC | 1 | U | ADD | ALU | none | pc+4 |
| JAL | 1 | (unused) | 1 | J | ADD | PC4 | none | pc+imm |
| JALR | 1 | RS1 | 1 | I | ADD | PC4 | none | (rs1+imm)&~1 |
| Bxx | 0 | RS1 | 1 | B | ADD | (unused) | none | taken ? pc+imm : pc+4 |
| Loads | 1 | RS1 | 1 | I | ADD | MEM | read | pc+4 |
| Stores | 0 | RS1 | 1 | S | ADD | (unused) | write | pc+4 |
| OP-IMM | 1 | RS1 | 1 | I | from funct3 | ALU | none | pc+4 |
| OP | 1 | RS1 | 0 | (unused) | from funct3, bit 30 | ALU | none | pc+4 |
| FENCE | 0 | | | | | | none | pc+4 |
| ECALL/EBREAK | 0 | | | | | | none | pc+4, then halt |

The JAL and branch targets use a separate adder (`pc + imm`) instead of the ALU, so the ALU stays free for the JALR target and for comparisons. In a pipeline this separation lets the branch target be computed earlier.

## Memory map

| Address | Size | Device |
|---|---|---|
| `0x0000_0000` to `0x0000_FFFF` | 64 KiB | RAM: code, data, stack. Reset PC is 0. Stack starts at the top. |
| `0x1000_0000` | 4 bytes | CONSOLE, write-only. A store with byte lane 0 enabled emits the low byte as a character. Reads return 0. |
| anything else | | Unmapped. Reads return 0, writes are dropped, and a simulation `$error` fires. |

Memory is little-endian, as RISC-V requires.

## Design decisions

Each decision lists what was chosen, why, and what it costs.

### Single-cycle first

Chosen because it is the simplest correct implementation of the ISA: one instruction per cycle, no hazards, no forwarding, CPI of exactly 1. Every later optimisation (pipelining) can then be checked against both the reference model and this known-good core. The cost is a long critical path through two memory reads, so the clock frequency will be low.

### Combinational-read memory with two ports

A single-cycle core needs the instruction and the load data in the same cycle, so the memory must return data in the same cycle the address is presented. `cf_mem` does that with one array and two read ports. This is fine for simulation. FPGA block RAM only does synchronous reads, so this model will not map to BRAM. For the FPGA milestone the options are (a) distributed/LUT RAM, which is small, (b) clocking memory on the opposite clock edge, which halves the timing budget, or (c) moving to the pipelined core where synchronous memory fits naturally. Option (c) is the plan; not yet confirmed.

### Unified address space (von Neumann memory map), separate ports (Harvard interface)

The core has separate instruction and data ports, which is what a pipeline will need. The SoC connects both to the same storage so that GCC output (.text, .rodata, .data in one image) works without a custom loader.

### Traps halt the core instead of jumping to a handler

Real RV32I systems handle exceptions through M-mode CSRs (mtvec, mepc, mcause). That needs Zicsr, which is outside the base ISA. Milestone 1 instead freezes the core and reports the cause on `trap_cause`, using the official mcause numbers (0, 2, 4, 6) so moving to real traps later does not change the numbering. The faulting instruction does not retire and changes no state, which matches the precise-exception rule.

### Misaligned loads and stores trap

The spec allows an implementation to either support misaligned accesses or raise an exception. Trapping keeps the LSU to one memory access per instruction. Software compiled by GCC for RV32I does not generate misaligned accesses unless the code itself casts pointers badly.

### Jump and branch targets must be 4-byte aligned

Without the C extension, IALIGN is 32, so a taken jump or branch to an address that is not a multiple of 4 raises instruction-address-misaligned. The check is on the jump itself, not on the later fetch, and it only applies when the branch is taken. There is a test for each of those cases.

### Illegal instructions are detected fully

The decoder checks funct3 and funct7 as well as the opcode. An undefined encoding such as `ADD` with funct7 = 0000001 (that is MUL, from the M extension) traps instead of silently executing as ADD. This catches toolchain misconfiguration, like compiling with `-march=rv32im` by mistake.

### x0 has no storage

The register file declares `regs[1:31]`. Reads of x0 return a constant 0 through a mux and writes to x0 are dropped. This makes "x0 is always zero" true by construction. The mutation test showed one consequence: making x0 writable is an equivalent mutant (no behaviour change), because there is nowhere to write it.

### Registers are cleared on reset

The ISA does not require it, and the cost is a reset input on 992 flip-flops, which also prevents the register file from mapping to LUT RAM on an FPGA (see RESULTS.md synthesis numbers). It is there to make simulation deterministic. Removing it is one of the decisions for the FPGA milestone.

### Synchronous, active-high reset

Synchronous reset keeps all state changes on the clock edge, which makes the timing analysis and the simulation simpler. Most FPGA vendors recommend synchronous reset for their flip-flops.

### Retirement trace ports (`ret_*`)

The core exports what each instruction did: PC, instruction word, destination register and value, memory address, masks, and store data. This is similar in spirit to the RISC-V Formal Interface (RVFI) but not compliant with it. The testbench compares these signals every cycle against the reference model, so a bug is reported at the exact instruction where it happens instead of thousands of cycles later when a final checksum is wrong. Synthesis removes these ports if nothing uses them.

### The reference model is written separately and in a different style

`reference_model/rv32i_iss.py` decodes by mnemonic with Python dictionaries and keeps memory as a byte array. It shares no code with the RTL. If both were written from the same mental model with the same structure, a shared misunderstanding of the spec would pass every test. The model was cross-checked against GCC: every directed program assembled by GCC passes its own self-checks on the model alone before it is used against the RTL.

### Assertions live in a separate bound module

`verification/sva/cf_core_sc_sva.sv` is attached with `bind`, so the RTL files contain no verification code and the synthesis flow never sees it.

## Known limitations

- No CSRs, no trap handler, no interrupts.
- FENCE is a no-op. That is correct for this single in-order hart with no caches, but will need revisiting if a cache or DMA engine is added.
- The memory model is simulation-only (combinational read).
- Unmapped accesses are flagged in simulation only. Hardware would need a bus error response.
- No performance counters yet (cycle, instret). Planned for the benchmarking milestone.
