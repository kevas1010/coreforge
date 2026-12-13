# Hands-on testing and debugging guide

This guide assumes C, Python, and basic digital logic, and no experience with SystemVerilog simulators, cocotb, or GTKWave. Do the sections in order. Each exercise has a "done when" line so you know when to move on. Write what you find in `docs/PROJECT_STATUS.md` and measured numbers in `docs/RESULTS.md`.

The exercises below are still open, and the project has only been run on cloud Linux so far. If a command here fails, that is a real finding: write it down.

## 1. Set up WSL2 on Windows

Everything runs in Linux. On Windows 11 the easiest route is WSL2 with Ubuntu 24.04, which also runs GTKWave through WSLg (Linux GUI apps show up as normal windows).

In PowerShell as administrator:

```powershell
wsl --install -d Ubuntu-24.04
```

Reboot if it asks, open "Ubuntu 24.04" from the Start menu, and create a user. Then inside Ubuntu:

```bash
sudo apt update
sudo apt install -y verilator yosys iverilog gtkwave \
    gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf \
    make g++ git python3 python3-pip
pip3 install --break-system-packages -r requirements.txt   # run this from the repo folder
```

Keep the repository inside the Linux filesystem (for example `~/coreforge`), not under `/mnt/c/...`. Builds on `/mnt/c` are many times slower.

If you would rather use Docker, `Dockerfile` in the repo root builds the same environment. It has not been built or tested yet, so if you use it, record whether it worked.

Check the versions:

```bash
verilator --version              # expect 5.020 on Ubuntu 24.04
riscv64-unknown-elf-gcc --version
python3 -c "import cocotb; print(cocotb.__version__)"   # expect 1.9.x
yowasp-yosys -V
```

Done when: all four commands print a version.

## 2. First run

```bash
make lint      # Verilator static checks, should print nothing but the command
make quick     # directed + trap tests, about 10 seconds
make test      # everything, under a minute
```

Done when: `make test` reports `273 passed` (every core-level test runs on both the single-cycle and the pipelined core). If the number is different, find out why before going further.

## 3. Read the design before touching it

Open these files in this order and, for each, write one sentence in your own words saying what it does:

1. `rtl/core/cf_pkg.sv`
2. `rtl/core/cf_imm_gen.sv`, with the spec's immediate-format figure open next to it. Check the B-type line bit by bit.
3. `rtl/core/cf_decoder.sv`
4. `rtl/core/cf_alu.sv`, `cf_branch_unit.sv`, `cf_lsu.sv`, `cf_regfile.sv`
5. `rtl/core/cf_core_sc.sv`

Then answer these without running anything. Check yourself with the simulator in section 4.

- What does `cf_imm_gen` output for the instruction word `0xfe000ee3`? (Hint: it is a branch. Which one, and where does it jump?)
- Why does the decoder only use `instr[30]` for SRAI and not for ADDI?
- In `cf_lsu`, why is store data replicated across all four lanes instead of shifted?
- What stops a trapping instruction from writing memory? Trace the signal from `trap_now` to `dmem_we`.

Done when: you can explain every block in the diagram in `docs/ARCHITECTURE.md` out loud without notes.

## 4. Your first waveform

```bash
make waves T=mem CORE=sc
gtkwave build/sim/sc/directed_mem/dump.vcd &
```

Start with the single-cycle core (`CORE=sc`): one instruction per cycle is much easier to read. Section 4b does the pipeline.

In GTKWave:

1. In the top-left tree (SST pane) expand `cf_soc`, then `g_core`, then `u_core`. The top level may show as an unnamed scope above it.
2. Select these signals and click "Append" (or drag them into the Signals pane): `clk`, `rst`, `pc`, `instr`, `alu_y`, `rd_addr`, `rd_wdata`, `rf_we`, `dmem_addr`, `dmem_we`, `dmem_be`, `dmem_wdata`, `dmem_rdata`, `halted`.
3. Right-click `pc`, `instr`, `alu_y` and the data signals, then choose Data Format, Hex.
4. Use the zoom-fit button (magnifier with a box) to see the whole run.
5. Save this view with File, Write Save File, as `scripts/core_sc.gtkw`, and commit it. Next time open it with `gtkwave build/sim/sc/directed_mem/dump.vcd scripts/core_sc.gtkw`.

Now find the first `sb` in `mem.S`. Open `build/programs/mem.dis` (the disassembly) to get its address, then find that `pc` value in the waveform.

Questions to answer from the waveform:

- What are `dmem_be` and `dmem_wdata` for `sb t1, 5(s0)`? Do they match what you expect from `cf_lsu.sv`?
- For the earlier `lb a1, 3(s0)`, what is `dmem_rdata` and what does `rd_wdata` become?
- On which clock edge does the register write actually happen?

Done when: you can point at the exact clock edge where each of those writes lands, and the values match your prediction.

## 4b. Watch the pipeline handle hazards

```bash
make waves T=hazards CORE=pipe
gtkwave build/sim/pipe/directed_hazards/dump.vcd &
```

Add from `cf_soc.g_core.u_core`: `clk`, `pc`, `if_id` (expand the struct and add `valid`, `pc`, `instr`), the same three fields of `id_ex`, `ex_mem` and `mem_wb`, then `stall`, `flush`, `ex_redirect`, `fwd_exmem_rs1`, `fwd_memwb_rs1`, `fwd_exmem_rs2`, `fwd_memwb_rs2`, `ret_valid`, `ret_pc`. Show the PCs in hex.

Find these three moments using `build/programs/hazards.dis` for the PCs:

1. The first load-use pair (`lw t1, 0(s0)` then `addi t2, t1, 1`). Find the cycle where `stall` is high. What happens to `pc`, to `if_id`, and to `id_ex.valid` on the next edge? Which forwarding signal is high when the `addi` finally reaches EX?
2. The `j 2f` with two shadow instructions after it. Find the cycle where `flush` is high, and check that the two wrong-path instructions never reach `mem_wb` with `valid = 1`.
3. The "forwarding priority" block (three `li t0` in a row, then `addi t1, t0, 0`). When the `addi` is in EX, which of `fwd_exmem_rs1` and `fwd_memwb_rs1` are high, and which one wins?

Then predict, before checking `make cpi`: how many cycles does `hazards.S` take on the pipeline? Use cycles = instructions + 4 + stalls + 2 x redirects.

Save the view as `scripts/core_pipe.gtkw`.

Done when: you can draw the five stages for those three moments on paper, cycle by cycle, and they match the waveform.

## 5. Break the design on purpose

This is the fastest way to learn what the tests actually check.

### 5a. Watch a lock-step failure

Edit `rtl/core/cf_alu.sv` and change `ALU_SLTU` to compare signed:

```systemverilog
ALU_SLTU: y = {31'b0, $signed(a) < $signed(b)};
```

Run `make quick`. Read the failure message (you will see it twice, once per core). It names the cycle, the PC, the instruction, which trace signal differs, and the RTL and reference values.

Then:

1. Look up that PC in `build/programs/alu.dis`.
2. Run `make iss T=alu` to see what the reference model did at that instruction.
3. Open the waveform (`make waves T=alu CORE=sc`) and look at `alu_a`, `alu_b`, `alu_y` at that PC.
4. Undo the change (`git checkout rtl/core/cf_alu.sv`).

Done when: you can explain the failure message line by line.

### 5b. Run the mutation check

```bash
make mutation
```

It applies 27 known bugs one at a time (13 in shared logic or the single-cycle core, 14 in the pipeline). All should be caught. It takes 15 to 20 minutes. Pick two mutants from `scripts/mutation_smoke.py` and, for each, predict which test will catch it before you look at the output.

### 5c. Make every assertion fire (open task)

So far only a deliberately false assertion has been shown to stop the simulation. Nobody has shown that each real assertion in `verification/sva/cf_core_sc_sva.sv` (12 properties) and `verification/sva/cf_core_pipe_sva.sv` (17 properties) can fail. For each property:

1. Make the smallest RTL change that should violate it. Example for `a_store_has_lanes`: force `dmem_be` to `4'b0000` in `cf_core_sc.sv`.
2. Run one short test and confirm the log shows `Assertion failed in ...<property name>`.
3. Undo the change.

Some properties may be impossible to violate without also failing a Python check first. That is fine; note which ones and why.

Done when: you have a table in `docs/RESULTS.md` listing each property, the change you made, and whether it fired.

## 6. Add something yourself

Pick at least two:

1. A directed test for `sltu` and `bltu` with operands where only the top bit differs. Copy the style of `alu.S`, add the name to `DIRECTED` in `verification/cocotb/test_core.py`, and make it pass on both cores.
2. A trap test for LHU at an odd address.
3. A new coverage bin: "a load immediately after a store to the same address". Add it in `verification/lib/coverage_model.py`, run `make coverage`, and see if the random tests hit it. If not, change the generator so they do.
4. Allow the random generator to make backward branches without infinite loops. (Hint: a loop counter in a reserved register.) This matters more now: loops are where the pipeline flushes most.
5. Add pipeline functional coverage bins: "EX/MEM forwarded to rs1", "MEM/WB forwarded to rs2", "load-use stall before a branch", "flush by JALR". You will need the testbench to sample the forwarding signals, which are inside the core (`dut.g_core.u_core.fwd_exmem_rs1`).

## 7. Debugging checklist

When a test fails, in this order:

1. Read the whole assertion message. It usually says exactly what differs.
2. Find the PC in the `.dis` file (directed) or regenerate the program for that seed and disassemble it (random). `build/random_programs/seedN.hex` is the program image.
3. Run the same program on the reference model: `python3 scripts/run_iss.py <hex>`.
4. Dump waves for just that test: `CF_WAVES=1 python3 -m pytest -q -k "<test name> and <sc or pipe>"` inside `verification/cocotb`. If a test fails on `pipe` but passes on `sc`, the bug is almost certainly in the hazard logic.
5. In the waveform, start from the wrong value and trace backwards one signal at a time until you find the first signal that is wrong. The bug is in the logic that drives it.
6. Before blaming the RTL, ask whether the reference model or the test could be wrong. Check the spec.

Common beginner traps in SystemVerilog:

- Mixing signed and unsigned in one expression makes the whole expression unsigned.
- `<=` inside `always_ff`, `=` inside `always_comb`. Mixing them up causes simulation/synthesis mismatches.
- A missing default in an `always_comb` case infers a latch. Verilator `-Wall` warns about this.
- Bit widths: `32'd1` and `1` are not the same thing in a concatenation.

## 8. Open design decisions

These design choices are still open. Write the choice and the reason in `docs/ARCHITECTURE.md`.

1. Trap handling for milestone 2: keep halting, or implement Zicsr plus mtvec/mepc/mcause so real trap handlers work and the official compliance tests can run?
2. FPGA memory: keep the single-cycle core simulation-only and put only the pipelined core on an FPGA, or adapt the single-cycle core to synchronous-read memory?
3. Register-file reset: keep it (deterministic simulation) or remove it (lets the register file map to LUT RAM)? Re-run `make synth` both ways and compare.
4. Resolve JAL in ID instead of EX? JAL needs no register, so it can redirect one stage earlier with no new forwarding. Measure `make cpi` before and after; `sort.c` has 145 redirects.
5. Which FPGA board to target. Consider what you can get from Purdue labs, and whether the open-source flow (Yosys + nextpnr) supports it.

## 9. Physical hardware (later)

Do not start this until the pipelined core and UART exist. When it is time:

1. Pick a board (decision 4).
2. Build the bitstream, program the board, and confirm a known pattern on LEDs before trying UART.
3. Connect UART through a USB-serial adapter or the board's built-in bridge, and confirm characters from a test program reach a terminal (PuTTY on Windows, or `screen` in WSL).
4. Measure: maximum clock that passes timing after place and route, LUTs, flip-flops, BRAM, DSP. Put the tool report files in the repo next to the numbers.

Only numbers you measured on real hardware or from real tool reports go into RESULTS.md.
