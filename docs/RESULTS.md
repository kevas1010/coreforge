# Measured results

Every number here came from a command that was actually run, with the tool versions listed. If you rerun something and get a different number, replace the entry and note the date and machine. Anything not measured yet is in the "Not measured" section at the bottom, not here.

## Run environment (2026-12-10)

Cloud Linux container, Ubuntu 24.04.5. Not yet rerun on a local machine.

| Tool | Version |
|---|---|
| Verilator | 5.020 (Ubuntu package) |
| cocotb | 1.9.2 |
| Python | 3.13 |
| riscv64-unknown-elf-gcc | 13.2.0 (Ubuntu package), used with `-march=rv32i -mabi=ilp32` |
| Yosys (synthesis) | 0.71 via `yowasp-yosys` (pip), using the `read_slang` frontend |
| Yosys (Ubuntu package) | 0.33, installed but cannot parse the RTL (no support for `module m import pkg::*;`) |
| GTKWave | not installed in the container (GUI tool) |

## Lint

`make lint` (Verilator `--lint-only -Wall --assert`, RTL plus SVA): no warnings, no errors.

## Regression (`make coverage`, milestone 1, single-cycle core)

134 passed, 0 failed, in 38.0 s wall time.

| Group | Tests | Result |
|---|---|---|
| Directed assembly programs (alu, branch, jump, mem, upper) | 5 | pass |
| C program (sort.c) | 1 | pass, console printed `sort ok, checksum=0x558ea511` |
| Trap tests | 15 | pass |
| EBREAK halts, not-taken misaligned branch does not trap | 2 | pass |
| Constrained-random programs, seeds 0 to 99, 400 body instructions each | 100 | pass |
| Constrained-random with misaligned accesses, 10 seeds | 10 | pass |
| ALU unit test (1,440 corner vectors + 20,000 random) | 1 | pass |

Every core-level test ran in lock-step against the reference model, with all assertions enabled, and with 8 extra cycles checked after halt.

Earlier in development, a 200-seed random run (`CF_RANDOM_SEEDS=200`) also passed (234 tests), but that was before a change to the random generator, so it is not counted here.

### Cycles and instructions (directed and C programs)

| Program | Instructions retired | CPI |
|---|---:|---:|
| alu.S | 164 | 1.0 |
| branch.S | 66 | 1.0 |
| jump.S | 44 | 1.0 |
| mem.S | 106 | 1.0 |
| upper.S | 48 | 1.0 |
| sort.c (`-O2`) | 848 | 1.0 |

CPI is 1.0 by construction in a single-cycle core; the testbench confirmed one retirement per cycle (`a_progress` assertion and the retired count). The testbench log reports one more cycle than instructions because it counts the cycle in which it observes the halt.

## Coverage

### Functional coverage (`build/coverage/functional_coverage.md`)

181 of 181 bins hit (100%), merged over 133 core-level runs. Bin definitions are in `verification/lib/coverage_model.py`. This measures what the stimulus exercised; see VERIFICATION_PLAN.md for what it does not cover.

### Verilator code coverage (line + toggle, merged with `verilator_coverage`)

333 of 346 points (96.0%). The 13 uncovered points, from `build/coverage/annotated/`:

| Location | Why it is not covered |
|---|---|
| `cf_decoder.sv` lines 41 to 48, function `f3_to_alu` | Probably because Verilator inlines function bodies, so the function's own lines are never counted. Every case is exercised: all ALU mnemonics have functional coverage hits. |
| `cf_alu.sv` default branch | Unreachable: all 10 enum values have explicit cases |
| `cf_imm_gen.sv` default branch | Unreachable: all 5 enum values have explicit cases |
| `cf_mem.sv` plusarg and `$readmemh` lines | Execute at time 0 in an `initial` block; appear to be counted before coverage collection starts. Not investigated further. |
| `cf_core_sc.sv` declaration of `trap_now_cause` | Reported on a declaration line; likely a toggle point on the upper bits. Not investigated further. |

The function-inlining, `initial` block, and declaration-line explanations are guesses and should be checked.

## Mutation check (`make mutation`)

13 of 13 mutants caught, 1 min 42 s.

| Mutant | Caught by |
|---|---|
| SRA implemented as SRL | directed alu |
| SLT compares unsigned | directed alu |
| shift amount uses bit 5 | directed alu |
| BGE uses strict `>` | directed branch |
| JALR keeps bit 0 | directed jump |
| LH zero-extends | directed mem |
| SB always writes lane 0 | directed mem |
| x0 reads as all ones | directed alu |
| register file also written on stores | directed mem |
| B-immediate bit 11 dropped | directed branch |
| OP-IMM uses bit 30 for SUB | directed alu |
| CSR instruction not flagged illegal | trap illegal_csrrw |
| halt not sticky | directed alu (post-halt check) |

The first mutation run, before fixes, had 3 survivors: the shift-amount mutant (fixed by adding shift-by-32 and shift-by-minus-1 checks to `alu.S`), the halt mutant (fixed by checking 8 cycles after halt), and "x0 writable", which turned out to be an equivalent mutant because the register file has no x0 storage. It was replaced with two mutants that do change behaviour.

## Assertion sanity check

A deliberately false property (`pc == 0`) was added temporarily. The simulation stopped with `Assertion failed in cf_soc_sc.u_core.u_sva.a_bogus` and the test failed. This shows that SVA failures abort the run. It does not show that each real property can fire; that is an open task in HUMAN_TESTING.md section 5c.

## Synthesis (`make synth`, core only, no memories)

Logic synthesis only. No place and route, so no timing and no Fmax.

Generic gates (`synth -flatten`): 6,447 cells.

| Cell type | Count |
|---|---:|
| `$_MUX_` | 2,217 |
| `$_AND_` | 1,065 |
| `$_NAND_` | 1,056 |
| `$_SDFFCE_PN0P_` (flip-flop with sync reset and enable) | 992 |
| `$_OR_` | 344 |
| `$_ORNOT_` | 220 |
| `$_ANDNOT_` | 132 |
| `$_NOR_` | 107 |
| `$_NOT_` | 100 |
| `$_XNOR_` | 78 |
| `$_XOR_` | 68 |
| `$_SDFFE_PP0P_` | 36 |
| `$_DFFE_PP_` | 32 |

Lattice iCE40 mapping (`synth_ice40`): 4,287 cells.

| Cell | Count |
|---|---:|
| SB_LUT4 | 3,079 |
| SB_DFFESR | 1,027 |
| SB_DFFE | 26 |
| SB_DFFSR | 1 |
| SB_CARRY | 154 |

The 992 reset flip-flops are the 31 x 32-bit register file. Because the registers are cleared on reset and read asynchronously on two ports, the tool cannot use RAM blocks for them.

## Not measured yet

- Maximum clock frequency (needs place and route)
- FPGA resource use after implementation
- Anything on physical hardware
- Docker image build (the container had no Docker daemon; the Dockerfile is untested)
- GitHub Actions run (the workflow file has not run yet)
- Any result on a local machine (WSL2)
