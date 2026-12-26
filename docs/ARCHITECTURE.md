# CoreForge architecture

This document covers milestone 1, the single-cycle RV32I core (`cf_core_sc`), and milestone 2, the five-stage pipelined core (`cf_core_pipe`). Both implement the same ISA, share the decoder, immediate generator, register file, ALU, branch unit and LSU, and plug into the same SoC (`cf_soc`, selected with the `PIPELINED` parameter). The single-cycle sections come first because the pipeline section builds on them. The memory system (memory ports, caches, DRAM models) comes after the pipeline and only applies to `cf_core_pipe`. Everything below describes the RTL as it exists in `rtl/`.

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

`cf_soc` wraps a core with a memory model (`cf_mem`) and a console register. Only the SoC is simulated as a whole; the core alone is what gets synthesized.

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
| `rtl/soc/cf_mem_resp.sv` | Ready/valid front end for one `cf_mem` port, with a `LATENCY` parameter |
| `rtl/mem/cf_icache.sv` | Direct-mapped instruction cache |
| `rtl/mem/cf_dcache.sv` | Direct-mapped data cache, write-through or write-back |
| `rtl/mem/cf_mem_arbiter.sv` | Shares one memory port between both sides |
| `rtl/core/cf_core_pipe.sv` | Five-stage pipelined core: stage registers, forwarding, hazard unit |
| `rtl/soc/cf_soc.sv` | Either core plus caches, memory and console, address decode, bus sanity checks |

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

For each one I list what I picked, why, and what it costs.

### Single-cycle first

I started here because it is the simplest correct implementation of the ISA: one instruction per cycle, no hazards, no forwarding, CPI of exactly 1. Every later optimisation (pipelining) can then be checked against both the reference model and this known-good core. The cost is a long critical path through two memory reads, so the clock frequency will be low.

### Combinational-read memory with two ports

A single-cycle core needs the instruction and the load data in the same cycle, so the memory must return data in the same cycle the address is presented. `cf_mem` does that with one array and two read ports. This is fine for simulation. FPGA block RAM only does synchronous reads, so this model will not map to BRAM. For the FPGA milestone the options are (a) distributed/LUT RAM, which is small, (b) clocking memory on the opposite clock edge, which halves the timing budget, or (c) moving to the pipelined core where synchronous memory fits naturally. Option (c) is the plan, not yet confirmed.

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

## Milestone 2: five-stage pipeline

### Stages

```
        +------+     +------+     +------+     +------+     +------+
 pc --> |  IF  | --> |  ID  | --> |  EX  | --> | MEM  | --> |  WB  |
        +------+     +------+     +------+     +------+     +------+
        fetch        decode,      forward,     data         reg write,
                     imm, reg     ALU, branch, memory       retire,
                     read +       target, trap              halt
                     WB bypass    detection
                         ^            |  ^  ^                  |
                         |            |  |  +-- MEM/WB fwd ----+
                         |            |  +----- EX/MEM fwd
                         +------------+-- redirect / flush (2 cycles)
```

Each arrow between stages is a pipeline register (`if_id`, `id_ex`, `ex_mem`, `mem_wb`), written as a packed struct with a `valid` bit. A register with `valid = 0` is a bubble.

| Stage | Work |
|---|---|
| IF | Requests the instruction at `pc`. When it arrives it is latched into `if_id` with its PC. |
| ID | Decoder and immediate generator (the same modules as milestone 1). Register file read, with a bypass from WB. Works out whether the instruction really reads rs1 and rs2 (`uses_rs1`, `uses_rs2`). |
| EX | Forwarding muxes, ALU, branch comparator, branch/jump target, next PC, and every trap check. Redirects fetch on a taken branch or jump. |
| MEM | Data memory access through the LSU. The instruction stays here until memory responds, for stores as well as loads. |
| WB | Register file write, retirement trace (`ret_*`), and halt. |

### Data hazards

| Producer distance | How the value gets to the consumer |
|---|---|
| 1 (producer in MEM when consumer is in EX) | EX/MEM to EX forwarding |
| 2 (producer in WB) | MEM/WB to EX forwarding |
| 3 (producer writing the register file while consumer is in ID) | WB to ID bypass, since the register file is written at the end of the cycle |
| 4 or more | Normal register read |
| Load followed immediately by a use | One-cycle stall, then MEM/WB forwarding |

When both forwarding sources match, the EX/MEM one wins because it is the younger write. Forwarding from x0 is blocked, so `addi x0, x0, 5` followed by a read of x0 still sees 0.

The load-use check only fires when the instruction in ID actually reads the register. A LUI or JAL after a load never stalls, even if the bits where rs1 would be happen to match.

### Control hazards

Fetch always predicts "not taken" and keeps going at pc + 4. Branches and jumps resolve in EX. On a taken branch, JAL, or JALR, the core loads the target into the PC and turns the two younger instructions (in IF/ID and ID/EX) into bubbles. The penalty is 2 cycles per redirect. There is no branch predictor.

### Traps, ECALL and EBREAK

All trap checks happen in EX: illegal instruction (flagged by the decoder in ID and carried along), misaligned jump target, and misaligned load or store. ECALL and EBREAK are also acted on in EX. When EX holds one of these:

1. Everything younger (IF/ID, ID/EX) is flushed and `fetch_stop` is set, so nothing new enters the pipeline.
2. The instruction moves on with its write enables cleared (for a trap). The store path has a second, independent gate (`mem_active` checks `!ex_mem.trap`), so a trapping store can never reach memory even if one gate were broken.
3. Older instructions already in MEM and WB complete normally.
4. When the instruction reaches WB the core halts. ECALL/EBREAK retire first; a trapping instruction does not retire, and `ret_trap` reports it.

This makes traps precise: every older instruction has completed, and no younger one has changed anything.

### Cost of each cycle lost

On a program that halts normally, the pipelined core takes

`instructions + 4 + load-use stalls + 2 x redirects + fetch stall cycles + data stall cycles`

The 4 is the time to fill the pipeline before the first instruction reaches WB. The testbench checks this formula at the end of every run that halts normally, so a wrong counter fails the test.

The core reports each kind of lost cycle on its own output:

| Output | High when |
|---|---|
| `stall_load_use` | A load-use bubble enters EX |
| `flush_redirect` | A taken branch or jump leaves EX (2 cycles each) |
| `stall_data` | The pipe is frozen waiting for a load or store |
| `stall_fetch` | A bubble that IF left behind while waiting for a fetch moves from ID to EX |

`stall_fetch` counts the bubble one stage after IF creates it. With slow memory, IF/ID is usually already empty when a branch redirects, and the redirect would have cleared that slot anyway. Counting in IF would charge the same cycle to both the fetch and the redirect. The same goes for bubbles behind the final ECALL. When both ports are waiting, the cycle is a data stall, because the frozen pipe could not have taken the instruction.

### Memory ports and waiting

Each port has a request side and a response side:

```
imem: req_valid, req_ready, req_addr                          resp_valid, resp_rdata
dmem: req_valid, req_ready, req_addr, req_we, req_be, req_wdata   resp_valid, resp_rdata
```

- A request is accepted in a cycle where `req_valid && req_ready`. Until then the core holds it unchanged.
- The response comes in the same cycle as the acceptance or in any later one. Same-cycle responses are what keep zero-latency memory at its old cycle counts.
- Each port has at most one request outstanding.
- Stores get a response too, and wait for it.
- `req_valid` and the request fields depend only on registers, never on `req_ready` or `resp_valid`, so memory can answer combinationally without a loop.

| Situation | What the pipeline does |
|---|---|
| IF waiting | PC holds and `if_id` takes a bubble each cycle. ID, EX, MEM and WB keep moving. |
| MEM waiting (`mem_wait`) | PC, `if_id`, `id_ex` and `ex_mem` freeze and `mem_wb` takes a bubble, so nothing retires or writes a register. |
| Both waiting | The MEM wait wins. The fetch can still finish: its instruction goes into a one-entry buffer (`ibuf`) until ID can take it. |
| Load-use stall during a MEM wait | Everything is frozen anyway. The stall takes effect, and is counted, in the cycle MEM finishes. |
| Forwarding during a MEM wait | The instruction in WB retires in the first cycle of the wait. If EX was forwarding from it, `id_ex` captures the value then, since MEM/WB is empty afterwards. |

#### Redirect or halt while a fetch is unfinished

The rule: the old fetch runs to completion, its response is thrown away, and only then is the next fetch sent.

The PC moves to the target right away. If the fetch has not been answered by the end of that cycle, `if_kill` is set and `if_kill_addr` keeps the old address, so a request that has not been accepted yet does not change under the memory. The response that arrives while `if_kill` is set is dropped. Dropping the request instead would save cycles, but it needs a way to cancel, or tags to tell an old response from a new one.

A halt or trap works the same way. `fetch_stop` blocks new requests, and a fetch already under way finishes and is dropped. This can happen after the core has halted.

#### Which memory answers

The single-cycle core cannot wait, so `PIPELINED=0` stays wired straight to `cf_mem`. For the pipeline, `cf_soc` has two choices:

- `EXT_MEM=0`: `cf_mem` behind two `cf_mem_resp` instances, one per port, with a fixed `MEM_LATENCY` (default 0). This needs no Python.
- `EXT_MEM=1`: the `ext_*` ports of `cf_soc`, answered by a Python model in the testbench (`verification/cocotb/dram_model.py`).

The console and unmapped addresses never reach either one. `cf_soc` answers them in the same cycle.

### Caches

The path from the pipeline to memory is built from parameters of `cf_soc`:

```
 imem port --> cf_icache --------------------+
               (ICACHE_BYTES)                |
                                             +--> cf_mem_arbiter --> memory
 dmem port --> RAM? --> cf_dcache -----------+    (SHARED_PORT)
                |       (DCACHE_BYTES, WRITE_BACK)
                +-----> console, never cached
```

A size of 0 leaves the cache out. With `SHARED_PORT=0` each side gets its own memory port.

Both caches are direct-mapped, 1 KB with 16-byte lines unless a parameter says otherwise:

| Bits | Field |
|---|---|
| [31:10] | Tag |
| [9:4] | Index, 64 lines |
| [3:2] | Word in the line |
| [1:0] | Byte, handled by the byte enables |

A hit answers in the same cycle, so a cache that always hits gives the same cycle counts as zero-latency memory. On a miss the cache keeps `req_ready` low. The pipeline then holds its request unchanged, so the cache needs no copy of the address, mask or data. The refill reads the whole line in one burst, sets the valid bit with the last word, and the held request hits in the next cycle.

| Access | Write-through (`WRITE_BACK=0`) | Write-back (`WRITE_BACK=1`) |
|---|---|---|
| Load hit | Same cycle | Same cycle |
| Load miss | Refill the line | Write the old line back if it is dirty, then refill |
| Store hit | Write one word to memory and update the line | Update the line, mark it dirty |
| Store miss | Write one word to memory, line not loaded | Same as a load miss, then a store hit |

With a memory latency of L and W words per line, a refill costs L + W cycles, a write-through store L, and a dirty eviction another L + W. There is no write buffer.

#### Bursts

Memory requests carry `req_len`, the number of words minus one. A read gets one `resp_valid` per word, the first L cycles after acceptance and the rest in the cycles after it. A burst write sends word k in the k-th cycle after acceptance and gets one response at the end.

#### Arbiter

`cf_mem_arbiter` passes one request at a time. Data goes first when both sides ask, since a waiting load holds up the whole pipe. The pipeline has at most one data access per instruction and cannot start another without fetching, so instruction fetches cannot starve. A request that memory has seen stays selected until it is accepted, even if a data request shows up in the meantime.

#### FENCE and stale instructions

FENCE stays a no-op. The pipeline finishes each load or store before the next one starts, there is one hart, and nothing else reads memory, so no other observer can see accesses out of order.

The instruction cache does not watch stores. A program that writes over its own code can run the old instructions, and FENCE.I, which is how RISC-V software asks for that to be fixed, is still an illegal instruction here. None of the test programs modify code. In write-back mode, memory is also out of date until dirty lines are evicted; the testbench flushes them itself before it compares memory at the end of a run.

### DRAM models

Both models are in `verification/cocotb/dram_model.py` and handle one request at a time across both ports. They accept a request when idle and can take the next one the cycle after the last response.

`FixedDram` answers L cycles after acceptance. If both ports ask at once, data goes first. A data request that arrives while a fetch is in progress waits for it.

`RowDram` adds the row buffer. It has four banks with 1 KB rows (column in address bits [9:0], bank in [11:10], row above that) and leaves the last row used in each bank open:

| Access | Steps | Cycles |
|---|---|---:|
| Row hit | controller 5, tCAS 10 | 15 |
| Bank has no open row | controller 5, tRCD 10, tCAS 10 | 25 |
| Another row is open (conflict) | controller 5, tRP 10, tRCD 10, tCAS 10 | 35 |

These timings are placeholders in core cycles. They have the right shape and are not from a datasheet. Refresh and overlapping banks are not modelled.

### Pipeline design decisions

#### Resolve branches in EX, not ID

Resolving in ID would cut the penalty to 1 cycle, but the comparator in ID would need its own forwarding paths (from EX/MEM and MEM/WB, plus a stall when the branch depends on an ALU result one instruction ahead). Resolving in EX reuses the forwarding muxes that already exist. Measured cost: about 25% of all cycles in `sort.c` are redirect penalties (145 redirects x 2 = 290 cycles out of 1,162). Moving JAL resolution to ID is the cheapest improvement: JAL needs no register, so it can redirect from ID with no extra forwarding. This decision is still open.

#### Predict not-taken, no branch predictor

Simplest correct choice. Loops pay 2 cycles on every taken backward branch. A static "backward taken, forward not taken" rule, or a small BTB, would be the next steps once there is a benchmark that shows how much they help.

#### Traps detected in one place (EX)

Every exception and the halt instructions go through one flush path in one stage, so there is only one ordering rule to get right. The cost is that an illegal instruction found in ID waits one cycle before it takes effect, which does not matter for correctness.

#### Combinational memory by default

With the default zero latency, fetch and the MEM stage both get their data in the cycle they ask. This keeps the two cores directly comparable. It is still not BRAM-friendly. The natural FPGA fix for a pipeline is synchronous memory: present the address one stage early (the PC for IF, the address at the end of EX for MEM) so the data arrives in the right stage. That is planned for the FPGA milestone.

#### `uses_rs1` and `uses_rs2` computed in ID

Without them the hazard unit would stall on false dependencies (U-type and J-type instructions have immediate bits where rs1 and rs2 would be). They also let an assertion check that a load result is never forwarded from EX/MEM for an operand that is actually used.

#### Retirement from WB, with bubbles skipped

The trace comes from MEM/WB, so it describes instructions in program order exactly as the single-cycle core does, just later. The testbench skips cycles with no retirement and compares the rest against the reference model. That is why the same lock-step test, the same programs, and the same coverage model work on both cores.

## Open decisions

These are choices I still have to make:

1. Traps: keep halting, or add Zicsr with mtvec, mepc and mcause so real trap handlers work and the official compliance tests can run.
2. FPGA memory: put only the pipelined core on an FPGA, or adapt the single-cycle core to synchronous-read memory.
3. Register-file reset: keep it for deterministic simulation, or remove it so the register file can map to LUT RAM. `make synth` both ways will show the difference.
4. JAL in ID: JAL needs no register, so it can redirect one stage earlier with no new forwarding. `make cpi` before and after will show the gain; `sort.c` has 145 redirects.
5. Write buffer: a write-through store waits the full memory latency. A small buffer would hide most of that, at the cost of checking it on every load.
6. Which FPGA board to target, based on what Purdue labs have and what the open-source flow (Yosys and nextpnr) supports.

## Known limitations

- No CSRs, no trap handler, no interrupts.
- FENCE is a no-op and FENCE.I is illegal, so self-modifying code does not work with the instruction cache on (see FENCE and stale instructions).
- The memory model is simulation-only (combinational read).
- Unmapped accesses are flagged in simulation only. Hardware would need a bus error response.
- The caches read their arrays combinationally, like `cf_mem`, so they do not map to block RAM yet.
- Caches are direct-mapped only, block on every miss, and have no write buffer.
- No performance counters yet (cycle, instret) visible to software. The testbench counts cycles, stalls and redirects from outside. Counters for software are planned for the benchmarking milestone.
- The pipeline has no branch prediction, and branches and jumps resolve in EX (2-cycle penalty).
