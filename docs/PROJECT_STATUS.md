# Project status

Last updated: 2026-12-10. States used below:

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
| Lock-step cocotb testbench | done | `verification/cocotb/tb_core_sc.py` |
| Directed assembly tests (5) | done | |
| C test program with start-up code | done | `firmware/common/`, `verification/programs/c/` |
| Trap tests (17) | done | |
| Constrained-random generator and 110 seeds | done | |
| ALU unit test | done | |
| SVA properties (12) | done, partly | they pass; individual firing not shown (HUMAN_TESTING 5c) |
| Functional coverage model and report | done | 181/181 bins |
| Verilator code coverage | done | 96.0%; explanations for the rest partly guessed |
| Mutation check (13 mutants) | done | all caught |
| VCD waveform dump | done | file generated; never opened in GTKWave |
| GTKWave save file | todo | HUMAN_TESTING section 4 |
| Yosys logic synthesis (generic, iCE40) | done | no place and route |
| Dockerfile | unverified | no Docker daemon where it was written |
| GitHub Actions workflow | unverified | has not run yet |
| Run everything under WSL2 | todo | HUMAN_TESTING sections 1 and 2 |

## Failed

| Item | What happened |
|---|---|
| Synthesis with Ubuntu's Yosys 0.33 | Its SystemVerilog parser rejects `module m import pkg::*;`. Worked around with `yowasp-yosys` 0.71 and its `read_slang` frontend. |
| Installing sv2v from its GitHub release | Blocked in the build environment; not needed after the yowasp-yosys workaround. |

## Remaining milestones

| Milestone | State |
|---|---|
| 2. Five-stage pipeline with forwarding, stalls, hazard detection | todo |
| 3. Reference model (started early for milestone 1; needs CSR/trap support if milestone 2 adds it) | partly done |
| 4. Architectural regressions (riscv-arch-test), formal checks of assertions, backward random branches, reset mid-program | todo |
| 5. Synthesis with place and route, FPGA build scripts, configurable board support | todo |
| 6. Bare-metal C demos and UART | todo (console register exists in simulation only) |
| 7. Benchmarks: CPI on real programs, Fmax after implementation, resource use | todo |
| 8. Optional matrix-multiply accelerator | todo |
