# CoreForge verification plan

Scope: the single-cycle core (milestone 1) and the five-stage pipelined core (milestone 2). Both run the identical test list through the same lock-step testbench; the pipeline adds its own directed test, assertions and mutants, listed in the milestone 2 sections below. It also runs again with slow memory and with caches (Memory waits, Caches).

Measured results for this plan are in [RESULTS.md](RESULTS.md). Nothing in this file is a result.

## Strategy

The core is checked four ways, from narrowest to broadest:

1. Unit test of the ALU against a Python model (corner values plus 20,000 random vectors).
2. Lock-step comparison of the whole core against an independent instruction set simulator (`reference_model/rv32i_iss.py`). After every retired instruction the testbench compares PC, instruction word, destination register and value, next PC, memory address, read and write byte masks, and store data. The first mismatch stops the test and names the instruction.
3. SystemVerilog assertions bound into the core (`verification/sva/cf_core_sc_sva.sv`) that check invariants every clock edge, independent of the program.
4. Self-checking programs. Each directed program compares its own results and reports pass/fail in `a0`, so a program is also meaningful on its own on the reference model, and on future hardware.

A fifth check verifies the verification: `scripts/mutation_smoke.py` inserts known bugs into the RTL one at a time and confirms the regression fails for each.

## Why lock-step against a reference model

Checking only final results (a checksum at the end of a program) finds bugs late and gives no clue where they happened. Lock-step checking finds the first instruction whose effect differs, which is usually the bug itself. The cost is that the reference model must be right. It is kept honest in two ways: it is written in a different style from the RTL, and every GCC-assembled directed program must pass its own self-checks on the model alone.

## Test inventory

### Directed programs (`verification/programs/asm/`, assembled by GCC)

| Program | What it covers |
|---|---|
| `alu.S` | Every R-type and I-type ALU op; signed overflow; INT_MIN/INT_MAX compares; SLTIU with a sign-extended immediate; shift amounts 0, 31, 32, 33, and -1 (only the low 5 bits count); SRAI with 0 |
| `branch.S` | All six branches taken and not taken; signed vs unsigned boundary values; equal operands for BGE/BGEU; a backward loop that must run exactly 5 times |
| `jump.S` | JAL link value; JAL with rd = x0; JALR target and link; JALR clears bit 0; negative JALR offset; JALR with rd == rs1 (link written after the target is computed); call/return |
| `mem.S` | LB/LH/LW/LBU/LHU at every legal offset with sign and zero extension; SB and SH write only their lanes; SH ignores the upper bits of rs2; negative offsets; load to x0; store then load the same word |
| `memwait.S` | Dependencies, load-use pairs, branches and ECALL behind a load or store that is still waiting (see Memory waits) |
| `upper.S` | LUI including 0xfffff and 0; AUIPC relative to its own address; writes to x0 from four instruction classes; FENCE as a no-op |

### C program (`verification/programs/c/sort.c`)

Insertion sort of 16 signed integers, a checksum, a byte/halfword packing check, and console output. Checks compiler-generated code (stack frames, calls, `-O2` scheduling), the C runtime start-up (`firmware/common/crt0.S`), .bss clearing, and the console register. The testbench also checks the console text.

### Memory benchmarks (`benchmarks/*.c`)

Six C programs: sequential sum, 64-byte stride, pointer chase, matrix multiply, and a small and a big loop that compute the same value. They run in lock-step on both cores like sort.c. Each one also checks its own result against a value worked out ahead of time and prints `<name> ok` on the console, which the test checks. They exist to measure the memory system, so their job in the regression is to keep the numbers trustworthy: a benchmark that computed the wrong thing would make its CPI meaningless.

### Trap tests (generated in `verification/cocotb/test_core.py`)

Each is a NOP, the faulting instruction, then ECALL. The test passes only if the core halts with `trapped = 1` and the expected `trap_cause`, and the faulting instruction does not retire.

| Test | Expected cause |
|---|---|
| all-zero word, all-ones word, CSRRW, ADD with bad funct7, SLLI with funct7 = 0100000, branch funct3 = 010, JALR funct3 = 001, FENCE.I | 2 (illegal instruction) |
| LW at offset 1, LH at offset 3 | 4 (load address misaligned) |
| SW at offset 2, SH at offset 1 | 6 (store address misaligned) |
| JAL +6, JALR to 0x102, taken BEQ +6 | 0 (instruction address misaligned) |

Two more tests check the opposite: EBREAK halts without a trap, and a not-taken branch with a misaligned offset does not trap.

### Constrained-random programs (`verification/lib/random_program.py`)

- 100 seeds by default (`CF_RANDOM_SEEDS` to change), 400 body instructions each (`CF_RANDOM_LEN`).
- Prologue loads x1 to x29 with a mix of random and boundary values (0, 1, 0x7FF, 0x800, INT_MIN, INT_MAX, all ones, and others).
- Instruction mix weights: R-type 25, I-type 20, loads 14, stores 12, branches 10, immediate shifts 8, LUI 4, AUIPC 3, JAL 2, JALR 2, FENCE 1.
- 60% of register operands come from x0 to x7, so values are reused. This matters more once the pipeline has hazards.
- rd = x0 about 5% of the time on purpose.
- All loads and stores use x31 as the base (fixed at 0x8000) with offsets in a 4 KiB window, aligned to the access size.
- Branches and jumps only go forward by 1 to 4 instructions, so every program terminates.
- JALR targets have bit 0 set 30% of the time.
- 10 extra seeds mix in misaligned offsets; those programs usually trap partway, and lock-step checks every instruction up to and including the trap.

Each seed always produces the same program, so a failure is replayed by rerunning that seed.

### Unit test

`tb_alu.py` drives `cf_alu` directly: every op against every pair of 12 corner values (1,440 vectors) plus 20,000 random vectors.

## Assertions

| Property | Rule |
|---|---|
| `a_pc_aligned` | PC is always 4-byte aligned |
| `a_halt_sticky` | Once halted, stays halted until reset |
| `a_trap_implies_halt` | A trapped core is halted |
| `a_pc_frozen_when_halted` | PC does not change while halted |
| `a_no_write_when_halted` | No register write, load, or store while halted |
| `a_no_write_on_trap` | A trapping instruction writes nothing |
| `a_re_we_exclusive` | Never load and store in the same cycle |
| `a_store_has_lanes` | A store enables at least one byte lane |
| `a_x0_reads_zero_1/2` | Reading x0 on either port gives 0 |
| `a_trace_no_x0` | The trace never reports a value written to x0 |
| `a_progress` | When running and not trapping, an instruction retires every cycle |

The SoC adds two immediate assertions: no access to unmapped addresses, and no fetch outside RAM.

When the core halts, the testbench checks that the PC is at most 8 bytes past the last instruction, so fetch really stopped. It then runs 8 more cycles to check that it stays halted, keeps its PC, and retires nothing. This also gives the halt-related assertions clock edges to evaluate.

## Coverage requirements

### Functional coverage

Defined in `verification/lib/coverage_model.py`; `make coverage` writes `build/coverage/functional_coverage.md`. Required for milestone 1 sign-off: every bin hit at least once across the regression. The bins are:

- every one of the 40 mnemonics retired
- each branch both taken and not taken
- each load and store width at every legal byte offset (20 bins)
- every register as rd, rs1, and rs2 (96 bins)
- rd == rs1 (read-then-overwrite)
- a write to x0 that must be dropped
- JALR with bit 0 of the target set
- a taken backward branch
- a negative value from LB or LH (sign extension)
- shift by 0 and shift by 31
- signed overflow on ADD and on SUB
- each of the four trap causes

### Code coverage

Verilator line and toggle coverage, merged across all runs with `verilator_coverage`. Target: every uncovered point is either covered or explained. Points that cannot be covered in this design (default branches of complete case statements, function bodies that Verilator inlines) are listed in RESULTS.md.

### Mutation check

Every mutant in `scripts/mutation_smoke.py` must be caught. A surviving mutant is either a test gap (add a test) or an equivalent mutant (prove it and remove it).

## Expected behaviour summary

| Situation | Expected |
|---|---|
| Reset | PC = 0, all registers 0, not halted |
| Normal instruction | Retires in one cycle; CPI = 1.0 |
| Write to x0 | Dropped; x0 still reads 0 |
| ECALL or EBREAK | Retires, then the core halts |
| Illegal instruction | Halt, trapped = 1, cause 2; nothing written |
| Misaligned load/store | Halt, cause 4 or 6; memory and registers unchanged |
| Taken jump or branch to a non-multiple of 4 | Halt, cause 0; no link register write |
| Store to 0x1000_0000 | Low byte appears on the console output |
| Access to an unmapped address | Simulation `$error` |

## Milestone 2 additions

### Running the same tests on two cores

The SoC takes a `PIPELINED` parameter and pytest builds it twice. Every core-level test is parametrized as `[sc-...]` and `[pipe-...]`. The testbench only compares on cycles where `ret_valid` or `ret_trap` is high, so pipeline bubbles are skipped and the comparison is otherwise identical.

### hazards.S

| Block | Hazard path targeted |
|---|---|
| distance 1, 2, 3 dependencies | EX/MEM forwarding, MEM/WB forwarding, WB to ID bypass |
| three writes to t0 then a read | forwarding priority (youngest wins) |
| write to x0 then read x0 | x0 never forwarded |
| load then use as rs1, as rs2, as store data, as the next load's address | load-use stall on each operand |
| load, unrelated instruction, use | no stall needed, MEM/WB forwarding |
| branch on a just-computed value, branch on a just-loaded value | forwarding into the branch comparator, stall before a branch |
| taken jump followed by two instructions | flush (both shadow instructions write the console if they leak) |
| JAL link used immediately; JALR target just computed; JALR target just loaded | forwarding of PC+4 and into the JALR adder |
| back-to-back taken branches | consecutive redirects |
| store then load to the same address | memory ordering |
| five-deep dependency chain; loop with load-use and backward branch | sustained forwarding, stall inside a loop |
| a console store after the final ECALL | nothing past ECALL executes |

### Shadow stores in trap tests

Every trap test puts `sb x29, 0(x28)` (x28 = console, x29 = 'X') right after the faulting instruction, and two tests aim the misaligned store itself at the console. If anything after a trap, or the trapping store itself, reached memory, the console output would differ from the reference model's (empty) output.

### Pipeline assertions (`verification/sva/cf_core_pipe_sva.sv`)

The single-cycle invariants (PC aligned, halt sticky, trap implies halt, PC frozen and no writes when halted, store has lanes) plus:

| Property | Rule |
|---|---|
| `a_ret_one_kind` | A cycle never reports both a retirement and a trap |
| `a_stall_holds_pc` | A load-use stall holds the PC |
| `a_stall_bubble` | A load-use stall puts a bubble in EX |
| `a_stall_one_cycle` | A load-use stall lasts exactly one cycle |
| `a_flush_clears` | After a flush, IF/ID and ID/EX are both empty |
| `a_no_load_fwd_rs1/rs2` | A load result is never forwarded from EX/MEM to an operand that is used |
| `a_stop_fetch` | A halting or trapping instruction in EX stops fetch |
| `a_no_fetch_after_stop` | Nothing is fetched once fetch has stopped |
| `a_no_new_work_after_stop` | Nothing new enters EX after the stop |

### Pipeline mutants

14 mutants in `scripts/mutation_smoke.py` remove or break each forwarding path, the bypass, the stall, the flush, the fetch stop, both trapping-store gates together, and the branch target PC.

### Performance counters

The testbench counts cycles, retired instructions, retired loads and stores, load-use stalls (`stall_load_use`) and redirects (`flush_redirect`) for every run and writes them to `build/sim/<core>/<test>/stats.json`. `make cpi` tabulates them.

## Memory waits

### Runs with slow memory

| Test | Memory | What it is for |
|---|---|---|
| all `[pipe]` tests | `cf_mem_resp`, 0 cycles | Must show no fetch or data stalls, so cycle counts are the same as before the handshake |
| `test_rtl_latency` | `cf_mem_resp`, 3 cycles, without and with caches | The RTL responder with a delay |
| `test_latency` | `RandomMemory`, 0 to 8 cycles, ready dropped at random | The stall logic, on four builds: no cache, instruction cache, both caches, both with write-back. 3 seeds per program by default; `make latency` runs 100 (10 for matmul) |
| `test_latency_trap` | `RandomMemory`, without and with caches | The 17 trap programs: the trap must stay precise and the store behind it must not leak out while memory waits |
| `test_latency_random_program` | `RandomMemory` | 20 random programs, 5 of them with misaligned accesses |
| `test_dram` | `FixedDram`, 20 cycles (`make dram` runs 10, 20 and 50) | The CPI split |
| `test_dram_rows` | `RowDram` | The row-buffer model behind the caches |

`memwait.S` holds the directed sequences for this: a consumer frozen in EX while its producer leaves WB, a load-use pair stuck behind a store, a branch resolved while MEM waits, and ECALL behind a waiting store.

`RandomMemory` picks one of three profiles from the seed. With only uniformly slow memory, instructions are so far apart in the pipeline that they never depend on each other during a wait, and two mutants survived. One profile now answers fetches at once and delays only data, and another is mostly fast on both ports.

On top of the lock-step comparison, these runs check that:

- a waiting request never changes, and no port has two requests outstanding
- every retired load or store sent exactly one RAM request with the right address, byte mask and data
- the core sends at most one more fetch after it halts
- the model's memory equals the reference model's at the end
- the cycle formula in ARCHITECTURE.md holds (checked on every run that halts normally, whatever the memory)

`test_dram_model.py` checks the Python model's own timing without a simulator.

### Handshake assertions

| Property | Rule |
|---|---|
| `a_ireq_stable`, `a_dreq_stable` | A request holds until it is accepted |
| `a_ireq_one_outstanding`, `a_dreq_one_outstanding` | No new request while one is unanswered |
| `a_store_once` | A store in MEM is accepted once |
| `a_if_wait_holds_pc` | The PC holds while its fetch is unanswered |
| `a_mem_wait_holds_pc` | The PC holds while MEM waits |
| `a_mem_wait_no_commit` | Nothing retires, traps or writes a register after the first cycle of a MEM wait |
| `a_no_new_fetch_after_stop` | After a halt or trap, the only fetch left is the one being dropped |
| `a_one_stall_cause` | At most one of the stall outputs is high in a cycle |

`a_re_we_exclusive` is gone from the pipeline's list, because one `req_we` bit replaced the separate read and write enables.

### Handshake mutants

Thirteen `mem_*` mutants: the PC moves during an IF wait, a stale fetch is accepted after a redirect, a killed request changes address, fetch continues after a halt, MEM/WB is not bubbled during a wait, a load or store retires on acceptance instead of on the response, a store is sent twice, a frozen EX loses its forwarded value (rs1 and rs2), a load-use stall is counted on every frozen cycle, a fetch counts as sent before memory accepts it, and EX/MEM or IF/ID keeps moving during a data wait.

Two `cnt_*` mutants break the stall counters: a fetch bubble is counted even though a redirect or halt cleared it, and the first cycle of a data wait is missed. The cycle formula catches both.

CI does not run the mutation check on every push, since it rebuilds the simulator for every mutant. The `mutation` label on a pull request runs it with the assertions on and off (`.github/workflows/mutation.yml`). The `dram-sweep` label runs `test_dram` at 10, 20 and 50 cycles.

## Caches

`test_icache_unit` and `test_dcache_unit` drive one cache at a time with 5,000 accesses per run in a mix of sequential, random and conflicting addresses. `RandomMemory` answers the misses. Each is built with three geometries (size and line size), and the data cache in both write modes. Every access checks:

- the data, against a plain byte array
- hit or miss, against `CacheRef`, a small Python model of a direct-mapped cache
- with write-through, that the word is in memory when the store completes

At the end the data cache test pushes out the dirty lines and compares all of memory. Each test resets halfway and starts over with different memory contents, so a line that survives reset shows up as wrong data.

In the full core the lock-step comparison already catches a wrong load or instruction. These runs add `CacheRef` on the retired loads and stores, so a cache that returns the right data but misses when it should hit also fails, and they compare final memory with the reference model after flushing dirty lines.

### Cache and arbiter mutants

| Group | Bugs planted |
|---|---|
| Instruction cache | index from the wrong bits, a tag bit ignored, valid never set, wrong word returned, refill into the wrong line, valid bits kept across reset |
| Data cache | store hit leaves the cached word stale, wrong byte mask, write-back to the new address, dirty never cleared, dirty never set |
| Arbiter and decode | data can lock out fetch, a waiting request swapped for another, console stores treated as RAM |

### Average memory access time check

`scripts/sweep.py` works out the stall cycles from the miss counts alone and compares them with what the core counted, for every benchmark on fixed-latency DRAM:

`refill cycles = instruction misses x (L + W) + cycles waiting behind a data request`

`data stalls = load misses x (L + W) + stores x L + cycles waiting behind a fetch` (write-through)

`data stalls = (misses + write-backs) x (L + W) + cycles waiting behind a fetch` (write-back)

A difference above 1% (plus 50 cycles for short runs) stops the sweep.

### Still missing for the memory system

- Functional coverage bins for cache events: eviction of a dirty line by a load and by a store, a refill that is no longer needed after a redirect, both sides missing in the same cycle.
- Assertions inside the caches and the arbiter. The checks there are all in the testbench.
- Self-modifying code, which is not supported with an instruction cache.

### Still missing for the pipeline

- Functional coverage bins for pipeline events: each forwarding path used for rs1 and rs2, stall before each instruction class, flush by each branch type, a trap with older instructions still in MEM and WB.
- Random programs with backward branches, so loops stress the flush logic.
- A load-use stall and a redirect in the same cycle window as a trap (only partly hit by random misaligned programs).

## Failure modes to watch for

These are the bugs that single-cycle RV32I cores most often ship with. Each has at least one test or assertion aimed at it.

- B-type and J-type immediates assembled in the wrong bit order. The bits are scrambled in the encoding so the sign bit is always bit 31.
- SRA implemented as SRL, or `$signed` lost inside an expression so Verilog evaluates it unsigned.
- Shifts using 6 bits of the shift amount instead of 5.
- SLTIU comparing against a zero-extended immediate instead of a sign-extended one.
- Treating bit 30 as SUB for ADDI (it is part of the immediate there).
- LB/LH not sign-extending, or LBU/LHU sign-extending.
- SB/SH writing the whole word instead of one or two lanes.
- JALR not clearing bit 0, or writing the link register before reading rs1 when rd == rs1.
- AUIPC adding to pc + 4 instead of pc.
- Branch comparisons done unsigned for BLT/BGE or signed for BLTU/BGEU.
- x0 becoming writable.
- A trapping instruction still writing its destination register or memory.
- The core continuing to fetch after ECALL.

Pipeline-specific:

- Forwarding the wrong producer when two older instructions write the same register.
- Forwarding from x0.
- Missing the WB to ID case (value written and read in the same cycle).
- Stalling on rs1 but not rs2, or on registers an instruction does not read (a performance bug, not a functional one).
- Forwarding a load result from EX/MEM before the data exists.
- Flushing IF/ID but not ID/EX on a redirect, so one wrong-path instruction runs.
- Branch target computed with the PC of the wrong stage.
- A store younger than a trapping instruction reaching memory, or the trapping store itself.

With memory that waits:

- A fetch that was sent before a redirect being accepted as the target instruction.
- A store sent again because the pipe is still frozen on it.
- An instruction frozen in EX losing a forwarded value once its producer has left WB.
- One cycle counted under two causes, so the CPI split does not add up.
- A dirty line written back to the address of the line replacing it.

## Debugging a failing test

1. Read the whole failure message. It names the cycle, the PC, the instruction, the trace signal that differs, and the RTL and reference values.
2. Find the PC in the `.dis` file for a directed test. For a random test, regenerate the program for that seed and disassemble it; `build/random_programs/seedN.hex` is the program image.
3. Run the same program on the reference model: `python3 scripts/run_iss.py <hex>`.
4. Dump waves for just that test: `CF_WAVES=1 python3 -m pytest -q -k "<test name> and <sc or pipe>"` inside `verification/cocotb`. A test that fails on `pipe` but passes on `sc` almost always points at the hazard logic.
5. In the waveform, start from the wrong value and trace back one signal at a time to the first one that is wrong. The bug is in the logic that drives it.
6. Before blaming the RTL, check whether the reference model or the test could be wrong against the spec.

## How to add a test

- Directed: add `verification/programs/asm/<name>.S` using the `CHECK(reg, value)` macro, then add `<name>` to `DIRECTED` in `test_core.py`.
- Trap: add an entry to `TRAPS` in `test_core.py`.
- Coverage bin: add it to `all_bins()` and `sample()` in `coverage_model.py`.
- Mutant: add a tuple to `MUTANTS` in `scripts/mutation_smoke.py`.

## Not yet covered

- The official RISC-V architectural tests (riscv-arch-test) and riscv-tests. Both expect CSR support to signal pass/fail, so they need Zicsr or a custom environment.
- Formal verification of the assertions (for example with SymbiYosys).
- Each assertion being shown to fire on its own. So far one deliberately false property was shown to abort the simulation; the real properties have only been shown to pass.
- Backward random branches and loops.
- Reset in the middle of a program.
