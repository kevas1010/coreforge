# Project status

Last updated: 2026-12-25. States used below:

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
| Run everything under WSL2 | done | same results as the cloud; see RESULTS.md. The Dockerfile was not part of it |

## Milestone 2: five-stage pipeline

| Item | State | Notes |
|---|---|---|
| Pipelined core with forwarding, load-use stall, WB to ID bypass | done | `rtl/core/cf_core_pipe.sv` |
| Branch/jump resolution in EX with 2-cycle flush | done | predict not-taken |
| Precise traps and halt through the pipeline | done | detected in EX, take effect in WB |
| Shared SoC (`cf_soc`, `PIPELINED` parameter) and shared testbench | done | every core-level test runs on both cores |
| Hazard directed test (`hazards.S`) | done | |
| Shadow-store checks in trap tests | done | |
| Pipeline SVA properties (17) | done, partly | pass in every run; individual firing not shown |
| Pipeline mutants (14) | done | all caught, also with assertions disabled |
| CPI measurement and report (`make cpi`) | done | 1.162 overall |
| Memory benchmarks and zero-latency baseline (`benchmarks/`, `make bench`) | done | first step of the memory system; numbers in RESULTS.md, measured in CI |
| Ready/valid memory ports on the pipeline, with IF wait and MEM freeze | done | zero-latency cycle counts unchanged; passes with random and fixed latency |
| Handshake assertions and mutants (8) | done | all caught, also with assertions disabled |
| Fetch and data stall counters, cycle formula checked on every pipeline run | done | 3 counter mutants, all caught |
| Fixed-latency DRAM timing model in the testbench (`make dram`) | done | benchmarks measured at 10, 20 and 50 cycles in CI; row-buffer model next |
| Pipeline synthesis (generic, iCE40) | done | no place and route |
| Pipeline-specific functional coverage bins (forwarding paths, stalls, flushes) | todo | counted, not yet bins |
| Random programs with backward branches (loops) | todo | |
| Waveform of a stall and a flush, explained | todo | |

## Failed

| Item | What happened |
|---|---|
| Synthesis with Ubuntu's Yosys 0.33 | Its SystemVerilog parser rejects `module m import pkg::*;`. Worked around with `yowasp-yosys` 0.71 and its `read_slang` frontend. |
| Installing sv2v from its GitHub release | The download failed; not needed after the yowasp-yosys workaround. |
| Full milestone 2 mutation run in one go | Interrupted after 20 of 27 mutants, which left one RTL file mutated. The file was restored and the other 7 were rerun separately. The script now keeps a backup and restores it automatically. |

## Remaining milestones

| Milestone | State |
|---|---|
| Next: cache and DRAM timing model | todo |
| 2. Five-stage pipeline with forwarding, stalls, hazard detection | done in simulation (see above for open items) |
| 3. Reference model (started early for milestone 1; needs CSR/trap support if milestone 2 adds it) | partly done |
| 4. Architectural regressions (riscv-arch-test), formal checks of assertions, backward random branches, reset mid-program | todo |
| 5. Synthesis with place and route, FPGA build scripts, configurable board support | todo |
| 6. Bare-metal C demos and UART | todo (console register exists in simulation only) |
| 7. Benchmarks: CPI on real programs, Fmax after implementation, resource use | todo |
| 8. Optional matrix-multiply accelerator | todo |
