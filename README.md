# CoreForge

A RISC-V processor and hardware verification platform, written in SystemVerilog from the RISC-V specification and verified with Verilator, cocotb, SystemVerilog assertions, and an independent Python reference model.

Current state: two RV32I cores, verified in simulation against the same reference model and test suite. Milestone 1 is a single-cycle core. Milestone 2 is a five-stage pipeline with forwarding, load-use stalls, branch flushing and precise traps (measured CPI 1.162 across the regression). The testbench compares every retired instruction against a Python instruction set simulator, and it catches all 27 bugs that `make mutation` injects into the RTL, with or without the SystemVerilog assertions enabled.

Everything so far is simulation only, and there is no cache. The next step is a cache with a DRAM timing model. That, the FPGA flow, UART and accelerator are planned and not started. See [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md) for exactly what is done and what is not, and [docs/RESULTS.md](docs/RESULTS.md) for measured numbers.

## Quick start

Linux, or WSL2 on Windows (setup steps in [docs/HUMAN_TESTING.md](docs/HUMAN_TESTING.md)):

```bash
sudo apt install -y verilator gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf make g++ python3-pip gtkwave
pip3 install --break-system-packages -r requirements.txt

make lint        # Verilator -Wall
make test        # full regression on both cores
make cpi         # cycles, CPI, stalls, redirects per program
make coverage    # regression plus functional and code coverage reports in build/coverage/
make waves T=hazards CORE=pipe   # VCD for one directed test, open with gtkwave
make synth       # Yosys logic synthesis of the core
make mutation    # inject known bugs, confirm the tests catch each one
CF_NO_ASSERT=1 make mutation   # same, with the SystemVerilog assertions off
```

## Layout

| Directory | Contents |
|---|---|
| `rtl/core/` | Both cores and their shared parts: decoder, immediate generator, register file, ALU, branch unit, load/store unit |
| `rtl/soc/` | Simulation SoC (either core): dual-port memory model and console register |
| `verification/cocotb/` | Testbenches and the pytest regression |
| `verification/lib/` | Instruction encoder, random program generator, functional coverage model |
| `verification/sva/` | SystemVerilog assertions, bound into the core |
| `verification/programs/` | Directed assembly tests and C test programs |
| `reference_model/` | Python RV32I instruction set simulator |
| `firmware/` | C start-up code, linker script, bare-metal helpers |
| `synthesis/` | Yosys scripts |
| `benchmarks/` | Empty until milestone 7 |
| `scripts/` | Helpers: hex conversion, coverage merge, mutation check, ISS runner |
| `docs/` | Architecture, verification plan, testing guide, status, results |

## Documentation

- [ARCHITECTURE.md](docs/ARCHITECTURE.md): datapath, control, memory map, and why each design choice was made
- [VERIFICATION_PLAN.md](docs/VERIFICATION_PLAN.md): tests, coverage requirements, expected behaviour, failure modes
- [HUMAN_TESTING.md](docs/HUMAN_TESTING.md): hands-on exercises for running, debugging, and extending the design
- [PROJECT_STATUS.md](docs/PROJECT_STATUS.md): done, unverified, failed, and remaining work
- [RESULTS.md](docs/RESULTS.md): measured results only

## Roadmap

Next: a cache and a DRAM timing model for the pipelined core (not started).

Milestones:

1. Single-cycle RV32I core (done in simulation)
2. Five-stage pipeline with forwarding, stalls, and hazard detection (done in simulation)
3. Reference model extensions for traps and CSRs
4. Architectural compliance tests, more assertions, formal checks
5. Place and route, FPGA build infrastructure
6. Bare-metal C demos and UART
7. Benchmarks: CPI, Fmax, resource use
8. Optional: memory-mapped matrix-multiply accelerator

## References

- The RISC-V Instruction Set Manual, Volume I: Unprivileged ISA (riscv.org/specifications)
- The RISC-V Instruction Set Manual, Volume II: Privileged Architecture, for mcause values
- Verilator manual (verilator.org), cocotb documentation (docs.cocotb.org), Yosys manual (yosyshq.net)
