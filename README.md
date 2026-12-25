# CoreForge

CoreForge is my RISC-V processor project: two RV32I cores in SystemVerilog, built from the RISC-V spec and checked in simulation with Verilator, cocotb, SystemVerilog assertions and a separate Python reference model.

Where it stands:

- Milestone 1 is a single-cycle core, the known-good baseline.
- Milestone 2 is a five-stage pipeline (IF, ID, EX, MEM, WB) with forwarding, load-use stalls, branch flushing and precise traps. Measured CPI across the regression is 1.162.
- The cocotb testbench runs each program on the core and on a Python instruction set simulator at the same time, and compares every retired instruction. `make mutation` plants 27 known bugs in the RTL one at a time, and the testbench catches all 27, with or without the assertions turned on.

Everything is simulation only so far, and there is no cache yet. Adding a cache and a DRAM timing model is what I'm working on next (see the roadmap below). [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md) lists what is done and what isn't, and [docs/RESULTS.md](docs/RESULTS.md) has the measured numbers.

## Design choices

The full reasoning is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). The main ones:

- I started with a single-cycle core so the pipeline would have a simple, correct design to be compared against.
- The testbench checks in lock-step against a reference model instead of comparing a checksum at the end. A mismatch then points at the exact instruction where the bug happened. The reference model is written in a different style from the RTL and shares no code with it, so one misreading of the spec is less likely to pass in both.
- The tests get tested too. The mutation script breaks the RTL on purpose and confirms the regression fails each time. With assertions off, the first run showed the testbench missing one bug (fetch continuing after a halt), so the testbench now also checks the PC at halt and catches all 27 on its own.
- The pipeline resolves branches in EX and predicts not-taken. That reuses the existing forwarding paths, at a cost of 2 cycles per taken branch or jump. In `sort.c` that is about 25% of all cycles, so moving JAL to ID is the cheapest speedup left.
- Traps halt the core instead of jumping to a handler, because handlers need CSRs (Zicsr). The cause codes match the official mcause values so switching to real traps later won't change them.

## Quick start

Linux, or WSL2 with Ubuntu 24.04 on Windows:

```bash
sudo apt install -y verilator gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf make g++ python3-pip gtkwave
pip3 install --break-system-packages -r requirements.txt

make lint        # Verilator -Wall
make test        # full regression on both cores
make cpi         # cycles, CPI, stalls, redirects per program
make bench       # memory benchmarks only, then the CPI report
make coverage    # regression plus functional and code coverage reports in build/coverage/
make waves T=hazards CORE=pipe   # VCD for one directed test or benchmark, open with gtkwave
make synth       # Yosys logic synthesis of the core
make mutation    # inject known bugs, confirm the tests catch each one
CF_NO_ASSERT=1 make mutation   # same, with the SystemVerilog assertions off
```

On WSL2, keep the repo in the Linux filesystem (for example `~/coreforge`) rather than under `/mnt/c`, where builds are much slower.

## Layout

| Directory | Contents |
|---|---|
| `rtl/core/` | Both cores and their shared parts: decoder, immediate generator, register file, ALU, branch unit, load/store unit |
| `rtl/soc/` | Simulation SoC (either core): dual-port memory model and console register |
| `verification/cocotb/` | Testbenches and the pytest regression |
| `verification/lib/` | Instruction encoder, random program generator, functional coverage model |
| `verification/sva/` | SystemVerilog assertions, bound into the core |
| `verification/programs/` | Directed assembly tests and C test programs |
| `benchmarks/` | C programs that stress memory in known ways, for the memory system work |
| `reference_model/` | Python RV32I instruction set simulator |
| `firmware/` | C start-up code, linker script, bare-metal helpers |
| `synthesis/` | Yosys scripts |
| `scripts/` | Helpers: hex conversion, coverage merge, mutation check, ISS runner, CPI report |
| `docs/` | Architecture, verification plan, status, results |

## Documentation

- [ARCHITECTURE.md](docs/ARCHITECTURE.md): datapath, control, memory map, and the reasons behind each design choice
- [VERIFICATION_PLAN.md](docs/VERIFICATION_PLAN.md): tests, coverage requirements, expected behaviour, failure modes, how to debug a failing test
- [PROJECT_STATUS.md](docs/PROJECT_STATUS.md): done, unverified, failed, and remaining work
- [RESULTS.md](docs/RESULTS.md): measured results only

## Roadmap

### Next: memory system

The goal is to measure how many cycles the pipeline loses waiting on memory. Today both IF and MEM read `cf_mem` combinationally, so memory never stalls the core.

- [x] Ready/valid handshake on the instruction and data ports, with the pipeline stalling IF or freezing the whole pipe while it waits, verified with random-latency memory
- [ ] DRAM timing model in the cocotb testbench: fixed latency first (done), then row-buffer hits, misses and conflicts
- [ ] 1 KB direct-mapped instruction cache, unit-tested against a Python reference cache
- [ ] Direct-mapped data cache, write-through first, then write-back
- [ ] Cycle, stall, hit and miss counters, with CPI split into hazard stalls, branch redirects, fetch stalls and data stalls on small C benchmarks

The Python ISS stays the reference in lock-step the whole time, so the memory system can change timing but never results. Each new block gets its own planted bugs added to the mutation run.

### Later milestones

1. Single-cycle RV32I core (done in simulation)
2. Five-stage pipeline with forwarding, stalls, and hazard detection (done in simulation)
3. Reference model extensions for traps and CSRs
4. Architectural compliance tests, more assertions, formal checks
5. Place and route, FPGA build infrastructure
6. Bare-metal C demos and UART
7. Benchmarks: CPI, Fmax, resource use
8. Optional: memory-mapped matrix-multiply accelerator

## Tools

I used AI coding tools for documentation + enacting on the decisions I made while building this project. Every push runs lint, the full lock-step regression and synthesis in CI.

## References

- The RISC-V Instruction Set Manual, Volume I: Unprivileged ISA (riscv.org/specifications)
- The RISC-V Instruction Set Manual, Volume II: Privileged Architecture, for mcause values
- Verilator manual (verilator.org), cocotb documentation (docs.cocotb.org), Yosys manual (yosyshq.net)
