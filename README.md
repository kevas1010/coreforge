# CoreForge

A RISC-V processor and hardware verification platform, written in SystemVerilog from the RISC-V specification and verified with Verilator, cocotb, SystemVerilog assertions, and an independent Python reference model.

Current state: milestone 1, a single-cycle RV32I core, implemented and verified in simulation. The pipeline, FPGA flow, and accelerator are planned and not started. See [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md) for exactly what is done and what is not, and [docs/RESULTS.md](docs/RESULTS.md) for measured numbers.

## Quick start

Linux, or WSL2 on Windows (setup steps in [docs/HUMAN_TESTING.md](docs/HUMAN_TESTING.md)):

```bash
sudo apt install -y verilator gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf make g++ python3-pip gtkwave
pip3 install --break-system-packages -r requirements.txt

make lint        # Verilator -Wall
make test        # full regression
make coverage    # regression plus functional and code coverage reports in build/coverage/
make waves T=mem # VCD for one directed test, open with gtkwave
make synth       # Yosys logic synthesis of the core
make mutation    # inject known bugs, confirm the tests catch each one
```

## Layout

| Directory | Contents |
|---|---|
| `rtl/core/` | The core: decoder, immediate generator, register file, ALU, branch unit, load/store unit, top level |
| `rtl/soc/` | Simulation SoC: dual-port memory model and console register |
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

1. Single-cycle RV32I core (done in simulation)
2. Five-stage pipeline with forwarding, stalls, and hazard detection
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
