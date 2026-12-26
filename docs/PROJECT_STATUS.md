# Project status

Last updated: 2026-12-26. States used below:

- done: implemented and checked by a command that was run, with the result in RESULTS.md
- unverified: written but never run, or run only partly
- failed: tried and did not work
- todo: not started

## Milestone 1: single-cycle RV32I core

| Item | State | Notes |
|---|---|---|
| RTL for all 40 RV32I instructions | done | `rtl/core/` |
| Illegal instruction and misaligned access detection | done | halts with mcause value |
| Simulation SoC with RAM and console | done | `rtl/soc/` |
| Verilator lint clean with `-Wall` | done | |
| Python reference model (ISS) | done | `reference_model/rv32i_iss.py` |
| Lock-step cocotb testbench | done | `verification/cocotb/tb_core.py` |
| Directed assembly tests (5) | done | |
| C test program with start-up code | done | `firmware/common/`, `verification/programs/c/` |
| Trap tests (17) | done | |
| Constrained-random generator and 110 seeds | done | |
| ALU unit test | done | |
| SVA properties (12) | done, partly | they pass; each one not yet shown to fire on its own |
| Functional coverage model and report | done | 181/181 bins |
| Verilator code coverage | done | 96.0%; explanations for the rest partly guessed |
| Mutation check (13 mutants) | done | all caught |
| VCD waveform dump | done | file generated; never opened in GTKWave |
| GTKWave save file | todo | |
| Yosys logic synthesis (generic, iCE40) | done | no place and route |
| Dockerfile | unverified | not built or tested yet |
| GitHub Actions workflow | done | first run passed 2026-12-24 (lint, regression, coverage, synthesis) |
| Run everything under WSL2 | done | same results as the cloud up to `4c8a2df`; see RESULTS.md. The merged memory system still needs a local rerun. The Dockerfile was not part of it |

## Milestone 2: five-stage pipeline

| Item | State | Notes |
|---|---|---|
| Pipelined core with forwarding, load-use stall, WB to ID bypass | done | `rtl/core/cf_core_pipe.sv` |
| Branch/jump resolution in EX with 2-cycle flush | done | predict not-taken |
| Precise traps and halt through the pipeline | done | detected in EX, take effect in WB |
| Shared SoC (`cf_soc`, `PIPELINED` parameter) and shared testbench | done | every core-level test runs on both cores |
| Hazard directed test (`hazards.S`) | done | |
| Shadow-store checks in trap tests | done | |
| Pipeline SVA properties (26) | done, partly | pass in every run; individual firing not shown |
| Pipeline mutants (14) | done | all caught, also with assertions disabled |
| CPI measurement and report (`make cpi`) | done | 1.162 overall |
| Memory benchmarks and zero-latency baseline (`benchmarks/`, `make bench`) | done | first step of the memory system; numbers in RESULTS.md, measured in CI |
| Pipeline synthesis (generic, iCE40) | done | no place and route |
| Pipeline-specific functional coverage bins (forwarding paths, stalls, flushes) | todo | counted, not yet bins |
| Random programs with backward branches (loops) | todo | |
| Waveform of a stall and a flush, explained | todo | |

## Memory system

| Item | State | Notes |
|---|---|---|
| Ready/valid memory ports, IF and MEM waits | done | `rtl/core/cf_core_pipe.sv`; zero-latency cycle counts unchanged |
| Random-latency runs (0 to 8 cycles, ready drops) | done | 100 seeds per program, 10 for matmul (`make latency`) |
| Fetch and data stall counters | done | the cycle formula is asserted at the end of every normal run |
| Fixed-latency DRAM model, CPI split at 10, 20 and 50 cycles | done | `make dram` |
| Instruction cache, with unit test | done | `rtl/mem/cf_icache.sv` |
| Data cache, write-through and write-back, with unit test | done | `rtl/mem/cf_dcache.sv` |
| Shared memory port and arbiter | done | `rtl/mem/cf_mem_arbiter.sv` |
| Row-buffer DRAM model | done | timings are placeholders |
| Cache and DRAM sweep, chart, access-time check | done | `make sweep` |
| Memory-system mutants (29) | done | all caught, also with assertions disabled |
| Handshake assertions | done, partly | pass in every run; individual firing not shown for most |
| Functional coverage bins for cache events | todo | |
| Synthesis of the caches | todo | only the cores are synthesised |
| Caches that map to block RAM | todo | part of the FPGA work |
| Waveform of an IF wait, a MEM wait and a cache miss, explained | todo | |

## Failed

| Item | What happened |
|---|---|
| Synthesis with Ubuntu's Yosys 0.33 | Its SystemVerilog parser rejects `module m import pkg::*;`. Worked around with `yowasp-yosys` 0.71 and its `read_slang` frontend. |
| Installing sv2v from its GitHub release | The download failed; not needed after the yowasp-yosys workaround. |
| Full milestone 2 mutation run in one go | Interrupted after 20 of 27 mutants, which left one RTL file mutated. The file was restored and the other 7 were rerun separately. The script now keeps a backup and restores it automatically. |

## Remaining milestones

| Milestone | State |
|---|---|
| Cache and DRAM timing model | done in simulation |
| 2. Five-stage pipeline with forwarding, stalls, hazard detection | done in simulation (see above for open items) |
| 3. Reference model (started early for milestone 1; needs CSR/trap support if milestone 2 adds it) | partly done |
| 4. Architectural regressions (riscv-arch-test), formal checks of assertions, backward random branches, reset mid-program | todo |
| 5. Synthesis with place and route, FPGA build scripts, configurable board support | todo |
| 6. Bare-metal C demos and UART | todo (console register exists in simulation only) |
| 7. Benchmarks: CPI on real programs, Fmax after implementation, resource use | todo |
| 8. Optional matrix-multiply accelerator | todo |
