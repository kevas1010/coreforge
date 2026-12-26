# Measured results

Every number here came from a command that was actually run, with the tool versions listed. If you rerun something and get a different number, replace the entry and note the date and machine. Anything not measured yet is in the "Not measured" section at the bottom, not here.

## Memory system: caches and DRAM (2026-12-26)

The pipeline now waits for memory, and memory can be a fixed-latency or a row-buffer DRAM model, behind an optional instruction cache and data cache. Run in a Linux cloud container (Ubuntu 24.04): Verilator 5.020, riscv64-unknown-elf-gcc 13.2.0, cocotb 1.9.2, Python 3.13. All of it is simulation.

This replaces the handshake and the DRAM model in the "Fixed-latency DRAM" and "Ready/valid memory ports" sections below, because the caches need burst reads and writes, which the earlier versions did not have. The regression and mutation numbers are from 2026-12-26, after the merge with `main`. The sweep, the `make dram` table, `make latency` and synthesis are from 2026-12-25 (`4c8a2df`). The RTL, the DRAM models and the benchmarks have not changed since then.

The row-buffer timings (15, 25 and 35 cycles) are placeholders in core cycles, not datasheet values. They show how the access pattern matters. They do not predict any real part.

### Where the cycles go

Fixed DRAM latency of 20 cycles, 1 KB direct-mapped caches, 16-byte lines, one shared memory port (`make sweep`, all 120 runs in [sweep.csv](../benchmarks/results/sweep.csv)). The last four columns add up to the CPI. Base includes load-use stalls, which never pass 0.002.

![CPI split per benchmark](images/cpi_split.svg)

| Program | Cache | Cycles | CPI | Base | Redirects | Fetch stalls | Data stalls |
|---|---|---:|---:|---:|---:|---:|---:|
| seq_sum | none | 779,545 | 31.47 | 1.00 | 0.50 | 20.25 | 9.72 |
| seq_sum | I-cache | 161,077 | 6.50 | 1.00 | 0.50 | 0.01 | 4.99 |
| seq_sum | I + D, write-through | 103,305 | 4.17 | 1.00 | 0.50 | 0.02 | 2.66 |
| seq_sum | I + D, write-back | 87,017 | 3.51 | 1.00 | 0.50 | 0.02 | 2.00 |
| stride | none | 898,090 | 32.24 | 1.00 | 0.46 | 18.91 | 11.87 |
| stride | I-cache | 210,732 | 7.56 | 1.00 | 0.46 | 0.01 | 6.09 |
| stride | I + D, write-through | 219,418 | 7.88 | 1.00 | 0.46 | 0.01 | 6.40 |
| stride | I + D, write-back | 193,762 | 6.95 | 1.00 | 0.46 | 0.01 | 5.48 |
| ptr_chase | none | 694,348 | 31.57 | 1.00 | 0.40 | 18.31 | 11.86 |
| ptr_chase | I-cache | 165,046 | 7.50 | 1.00 | 0.40 | 0.02 | 6.09 |
| ptr_chase | I + D, write-through | 131,689 | 5.99 | 1.00 | 0.40 | 0.02 | 4.57 |
| ptr_chase | I + D, write-back | 116,585 | 5.30 | 1.00 | 0.40 | 0.02 | 3.88 |
| matmul | none | 2,855,458 | 27.42 | 1.00 | 0.42 | 22.24 | 3.76 |
| matmul | I-cache | 349,410 | 3.35 | 1.00 | 0.42 | 0.01 | 1.93 |
| matmul | I + D, write-through | 200,289 | 1.92 | 1.00 | 0.42 | 0.01 | 0.50 |
| matmul | I + D, write-back | 216,071 | 2.07 | 1.00 | 0.42 | 0.01 | 0.65 |
| small_loop | none | 779,587 | 23.65 | 1.00 | 0.25 | 22.36 | 0.04 |
| small_loop | I-cache | 42,307 | 1.28 | 1.00 | 0.25 | 0.01 | 0.02 |
| small_loop | I + D, write-through | 41,702 | 1.27 | 1.00 | 0.25 | 0.01 | 0.00 |
| small_loop | I + D, write-back | 41,702 | 1.27 | 1.00 | 0.25 | 0.01 | 0.00 |
| big_loop | none | 523,387 | 21.08 | 1.00 | 0.01 | 20.02 | 0.05 |
| big_loop | I-cache | 174,223 | 7.02 | 1.00 | 0.01 | 5.98 | 0.03 |
| big_loop | I + D, write-through | 173,659 | 6.99 | 1.00 | 0.01 | 5.98 | 0.00 |
| big_loop | I + D, write-back | 173,659 | 6.99 | 1.00 | 0.01 | 5.98 | 0.00 |

- Without a cache, fetch stalls are the largest part of every program, because every instruction pays the full latency.
- The instruction cache removes them for every program except big_loop. Its 3 KB loop body runs in order through a 1 KB cache, so each line is gone again before the next trip.
- All six together take 6,530,415 cycles without caches and 870,062 with both, 7.5 times fewer. Write-back brings that to 828,796.
- The data cache makes stride slower (7.88 against 7.56 with the instruction cache alone). Each load uses one word of a line and pays for four.
- stride and seq_sum also spend many of their data stalls in the start-up code, which clears `.bss` one word at a time: 4,096 of stride's 6,144 stores.

### CPI against DRAM latency, no cache

`make dram`. CPI, and the fetch and data parts of it.

| Program | L=10 | fetch | data | L=20 | fetch | data | L=50 | fetch | data |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| seq_sum | 16.48 | 10.25 | 4.74 | 31.47 | 20.25 | 9.72 | 76.42 | 50.25 | 24.68 |
| stride | 16.89 | 9.64 | 5.78 | 32.24 | 18.91 | 11.87 | 78.29 | 46.70 | 30.13 |
| ptr_chase | 16.54 | 9.36 | 5.78 | 31.57 | 18.31 | 11.86 | 76.68 | 45.17 | 30.11 |
| matmul | 14.36 | 11.11 | 1.83 | 27.42 | 22.24 | 3.76 | 66.58 | 55.62 | 9.54 |
| small_loop | 12.39 | 11.12 | 0.02 | 23.65 | 22.36 | 0.04 | 57.44 | 56.09 | 0.11 |
| big_loop | 11.04 | 10.01 | 0.03 | 21.08 | 20.02 | 0.05 | 51.20 | 50.06 | 0.13 |

The earlier DRAM model gave slightly lower counts, for example 773,370 cycles for seq_sum at L=20 against 779,545 here. On all six benchmarks at L=20 the difference is exactly one cycle per load or store that goes to RAM. A data access nearly always waits for a fetch to finish. The earlier model started it in the cycle the fetch finished, and this one starts it a cycle later. Fetch stalls are the same in both.

### Cache size and line size

CPI at fixed latency 20, both caches the same size, write-through.

| Program | 256 B | 512 B | 1 KB | 2 KB | 4 KB |
|---|---:|---:|---:|---:|---:|
| seq_sum | 4.17 | 4.17 | 4.17 | 4.17 | 3.43 |
| stride | 7.88 | 7.88 | 7.88 | 7.88 | 7.88 |
| ptr_chase | 5.99 | 5.99 | 5.99 | 5.99 | 5.99 |
| matmul | 4.83 | 2.79 | 1.92 | 1.77 | 1.77 |
| small_loop | 1.27 | 1.27 | 1.27 | 1.27 | 1.27 |
| big_loop | 6.99 | 6.99 | 6.99 | 5.11 | 1.21 |
| all six | 4.96 | 4.06 | 3.68 | 3.41 | 2.93 |

| Program | 8-byte lines | 16-byte lines | 32-byte lines |
|---|---:|---:|---:|
| seq_sum | 5.01 | 4.17 | 3.75 |
| stride | 7.72 | 7.88 | 8.20 |
| ptr_chase | 7.87 | 5.99 | 6.35 |
| matmul | 1.95 | 1.92 | 1.96 |
| small_loop | 1.28 | 1.27 | 1.26 |
| big_loop | 11.98 | 6.99 | 4.52 |
| all six | 4.46 | 3.68 | 3.46 |

big_loop only gets faster once most of its loop fits, and at 4 KB it drops to 1.21. stride and ptr_chase work on 16 KB and 8 KB, so no size here helps them. Longer lines help code and arrays read in order. stride does best with 8-byte lines.

### Write-through against write-back

| Program | CPI, write-through | CPI, write-back | Words written, write-through | Words written, write-back |
|---|---:|---:|---:|---:|
| seq_sum | 4.17 | 3.51 | 2,048 | 2,056 |
| stride | 7.88 | 6.95 | 6,144 | 12,108 |
| ptr_chase | 5.99 | 5.30 | 2,560 | 2,948 |
| matmul | 1.92 | 2.07 | 1,548 | 3,852 |
| small_loop | 1.27 | 1.27 | 0 | 0 |
| big_loop | 6.99 | 6.99 | 0 | 0 |

At latency 20 a single store costs 20 cycles, a four-word write-back 24, and loading the line after a store miss another 24. So write-back pays off when a line gets at least three stores, or two if a load has already brought it in. Filling whole arrays does that, and it is where stride's gain comes from: clearing `.bss` saves about 33,000 cycles, while its main loop, with one store per line, loses about 8,000. matmul loses overall, because 963 of its 1,548 stores miss.

### Row-buffer DRAM

| Program | No cache, fixed 20 | No cache, rows | Caches, fixed 20 | Caches, rows | Row hits | Row conflicts |
|---|---:|---:|---:|---:|---:|---:|
| seq_sum | 31.47 | 24.74 | 4.17 | 3.56 | 3,082 | 12 |
| stride | 32.24 | 27.16 | 7.88 | 6.48 | 8,298 | 167 |
| ptr_chase | 31.57 | 26.94 | 5.99 | 6.01 | 3,443 | 1,184 |
| matmul | 27.42 | 20.89 | 1.92 | 1.81 | 2,440 | 3 |
| small_loop | 23.65 | 18.02 | 1.27 | 1.26 | 18 | 0 |
| big_loop | 21.08 | 16.06 | 6.99 | 5.75 | 6,192 | 0 |

The hit and conflict counts are for the run with write-through caches. ptr_chase jumps between rows, so 26% of its accesses are conflicts, and with caches it runs no faster than on fixed latency. The programs that move through memory in order almost always hit the open row.

### Average access time check

At fixed latency the sweep works out the stall cycles from the miss counts (formula in VERIFICATION_PLAN.md) and compares them with the counted ones. Data stalls match exactly in every run, and instruction refill cycles are within 4 cycles.

### Mutation check

56 of 56 mutants caught, with the assertions off (`CF_NO_ASSERT=1`) and with them on: the 27 from milestone 2 plus 29 for the memory system. The last column is what caught each one with the assertions off.

| Mutant | Test that caught it | How it showed up |
|---|---|---|
| PC moves while a fetch is waiting | random latency, alu | wrong PC retired |
| old fetch accepted after a redirect | random latency, branch | wrong instruction retired |
| waiting fetch switches to the new address after a redirect | random latency, branch | request changed before it was accepted |
| fetch goes on after a halt | random latency, alu | extra fetch after the halt |
| WB repeats during a data wait | random latency, mem | same instruction retired twice |
| load or store finishes when accepted, before the answer | random latency, mem | wrong load data |
| store sent again while waiting | random latency, mem | second request while one is outstanding |
| frozen EX loses its forwarded rs1 value | random latency, memwait | wrong result |
| frozen EX loses its forwarded rs2 value | random latency, memwait | wrong result |
| load-use stall counted on every frozen cycle | random latency, hazards | counters do not add up to the cycle count |
| fetch counted as sent before memory accepts it | random latency, alu | request changed before it was accepted |
| EX/MEM not frozen during a data wait | random latency, mem | wrong PC retired |
| IF/ID keeps moving during a data wait | random latency, mem | wrong PC retired |
| fetch bubble counted even when a redirect or halt clears it | random latency, alu | counters do not add up to the cycle count |
| first cycle of a data wait not counted | random latency, mem | counters do not add up to the cycle count |
| instruction cache: index from the wrong bits | cache unit test | miss where the reference cache hits |
| instruction cache: one tag bit ignored | cache unit test | wrong data |
| instruction cache: valid never set | cache unit test | never answers |
| instruction cache: wrong word of the line | cache unit test | wrong data |
| instruction cache: refill goes to the wrong line | cache unit test | wrong data |
| instruction cache: valid bits survive reset | cache unit test | wrong data after the second reset |
| data cache: store hit leaves the old word in the line | cache unit test | wrong load data |
| data cache: byte mask reversed on a store hit | cache unit test | wrong load data |
| data cache: write-back goes to the new line's address | cache unit test | wrong load data |
| data cache: dirty never cleared | cache unit test | never answers |
| data cache: dirty never set | cache unit test | wrong load data |
| arbiter: data keeps the port, fetch starves | random latency with caches, alu | no halt within 2,000,000 cycles |
| arbiter: a waiting request is swapped for another | random latency with caches, mem | request changed before it was accepted |
| console stores treated as RAM | random latency, memwait | write outside RAM |

The first run of the first ten handshake mutants missed two: the frozen EX losing its forwarded value, and the stall counted twice. The random memory was equally slow on both ports, which keeps instructions too far apart to depend on each other during a wait. Two more latency profiles and `memwait.S` closed the gap.

With the assertions on, eight mutants are stopped by an assertion before the testbench notices: `a_no_load_fwd_rs1`, `a_no_load_fwd_rs2`, `a_no_new_work_after_stop`, `a_stop_fetch`, `a_if_wait_holds_pc`, `a_mem_wait_holds_pc`, `a_no_new_fetch_after_stop` and `a_one_stall_cause`. So those eight have been seen to fire on a real bug. The other pipeline assertions have only been seen to pass.

### Regression

536 passed, 0 failed, with coverage on, split over four processes.

| Group | Tests |
|---|---:|
| Both cores with zero-latency memory (the earlier regression plus `memwait.S`) | 287 |
| Waiting memory in RTL, 3 cycles, without and with caches | 28 |
| Random latency, 14 programs on four builds, 3 seeds (1 for matmul) | 56 |
| Random latency, 20 random programs on four builds, 3 seeds | 80 |
| Random latency, 17 trap programs without and with caches, 3 seeds | 34 |
| Fixed DRAM, 20 cycles, no cache | 14 |
| Row-buffer DRAM behind both caches | 14 |
| Cache unit tests | 9 |
| DRAM model on its own | 14 |

With zero-latency memory the pipeline still takes exactly the cycles it took before: the counts match on all 136 programs from milestone 2 and on the six benchmarks. The cycle formula with fetch and data stalls is checked at the end of every run that halts normally.

`make latency` also passed (136 tests at the time, before the trap programs were added, run in four processes): 100 random latency seeds for every program on all four builds, 10 for matmul, and 100 seeds for each of the 20 random programs.

Functional coverage is 181 of 181 bins on both cores. Line and toggle coverage is 724 of 742 (97%) for the pipeline with its caches and 347 of 377 (92%) for the single-cycle core. The new uncovered points are the burst-length signals, whose upper bits never toggle with fixed line sizes, the store path of the write-through cache inside the write-back build, and in the single-cycle build the memory ports it does not use.

### Synthesis of the core (`make synth`)

| | Before the memory ports | Now |
|---|---:|---:|
| Pipeline, generic cells | 8,503 | 8,804 |
| Pipeline, iCE40 SB_LUT4 | 3,285 | 3,460 |
| Pipeline, iCE40 flip-flops | 1,720 | 1,789 |

Logic synthesis only, and only of the core. The caches are not included. The 69 extra flip-flops are mostly the one-entry instruction buffer and the address of a fetch being dropped. The single-cycle core did not change in RTL (6,425 generic cells).

## Local rerun under WSL2 (2026-12-25 and 2026-12-26)

The checks in the table below, rerun on my own PC and compared with the cloud numbers in this file. The milestone 1 commit was not rerun. Every test count, cycle count and CPI came out the same. The only differences are small synthesis changes that follow the Yosys version.

| | |
|---|---|
| Machine | Windows 11, WSL2 (kernel 6.6.87.2), Ubuntu 24.04.3, Intel Core Ultra 7 255H |
| Simulation | Verilator 5.020, cocotb 1.9.2, Python 3.12.3, pytest 9.2.0 |
| Compiler | riscv64-unknown-elf-gcc 13.2.0 |
| Synthesis | Yosys 0.72 and 0.71 through `yowasp-yosys` |

The regression, the DRAM runs and the mutation check were split over several processes, so their run times are not comparable with the single-process ones below.

| Check | Commit | Local | Cloud |
|---|---|---|---|
| `make lint` | `6d53c27` | no warnings | no warnings |
| Regression with coverage | `6d53c27` | 422 passed, 18 skipped | 422 passed, 18 skipped |
| Zero-latency CPI, all programs and six benchmarks | `6d53c27` | 1.162 overall, every row the same | 1.162 overall |
| Random-latency slowdown, six benchmarks | `6d53c27` | same cycle counts | see below |
| DRAM at 10, 20 and 50 cycles, 18 runs | `6d53c27` | same cycles and CPI split | see below |
| Mutation check, assertions on / off | `6d53c27` | 38 of 38 / 38 of 38 | 38 of 38 / 38 of 38 |
| Regression, milestone 0 benchmarks | `486d5a5` | 285 passed | 285 passed |
| Regression, milestone 2 | `9287d16` | 273 passed | 273 passed |

Functional coverage on `6d53c27` is 181 of 181 bins on both cores. Line and toggle coverage is 351 of 369 (95%) for the single-cycle core and 530 of 570 (92%) for the pipeline. There is no recorded cloud number for this commit to compare those with.

### Synthesis and the Yosys version

`requirements.txt` accepts any `yowasp-yosys` from 0.50 on, so two machines can end up with different versions. Running both here reproduces the recorded numbers: milestone 2 with 0.71, and the ready/valid pipeline with 0.72.

| iCE40 SB_LUT4 | Yosys 0.71 | Yosys 0.72 | Recorded |
|---|---:|---:|---:|
| Milestone 2, pipeline | 3,285 | 3,283 | 3,285 |
| Milestone 2, single-cycle | 3,068 | 3,061 | 3,068 |
| Ready/valid ports, pipeline (`729d053`) | 3,563 | 3,565 | 3,565 |
| Fixed-latency DRAM, pipeline (`6d53c27`) | 3,588 | 3,572 | not recorded |
| Fixed-latency DRAM, single-cycle (`6d53c27`) | 3,079 | 3,076 | not recorded |

Generic cells on `6d53c27` are 9,161 for the pipeline and 6,406 for the single-cycle core, with either version.

### Caches and row-buffer DRAM

Commit `4c8a2df`, the cache and DRAM work before it was merged with `main`, was run too. Its results match the ones it reported in the cloud: 502 tests passed, the 120-run sweep wrote a `sweep.csv` identical to the committed one, the DRAM table at 10, 20 and 50 cycles is the same, the 100-seed latency run passed (136 tests), and 51 of 51 mutants were caught with assertions on and off.

The merged version, `ce40ac8`, was run on 2026-12-26 with the same tools and Yosys 0.72. Everything matches the memory system section at the top.

| Check on `ce40ac8` | Local | Cloud |
|---|---|---|
| `make lint` | no warnings | not listed |
| Regression with coverage | 536 passed | 536 passed |
| Functional coverage, both cores | 181 of 181 bins | 181 of 181 bins |
| Line and toggle coverage, pipeline / single-cycle | 724 of 742 / 347 of 377 | 724 of 742 / 347 of 377 |
| 120-run sweep | `sweep.csv` identical to the committed one | committed `sweep.csv` |
| DRAM at 10, 20 and 50 cycles, six benchmarks | same CPI, fetch and data parts | see the table at the top |
| 100-seed latency run | 170 passed | 136 passed on `4c8a2df`, before the 34 trap tests were added |
| Mutation check, assertions on / off | 56 of 56 / 56 of 56 | 56 of 56 / 56 of 56 |
| Pipeline synthesis | 8,804 cells, 3,460 SB_LUT4, 1,789 flip-flops | 8,804 cells, 3,460 SB_LUT4, 1,789 flip-flops |

## Fixed-latency DRAM and stall counters (2026-12-25)

This model and the pipeline's stall logic have since been replaced (see the memory system section at the top).

The testbench's DRAM model sits in front of both pipeline ports with no caches: one channel, one request at a time, data before fetch when both arrive together. The pipeline now counts fetch stall and data stall cycles. All runs were on the GitHub Actions `ubuntu-24.04` runner with the same tool versions as below. The local rerun is in the section above.

### Regression and mutation check

`make coverage`: 422 passed, 18 skipped. The 7 new runs are the directed programs and sort.c behind 20-cycle DRAM; the 18 skipped are the benchmark sweep, which runs separately. Every pipeline run that halts normally now checks cycles = instructions + 4 + load-use stalls + 2 x redirects + fetch stalls + data stalls, and it held on every one, at zero latency, under random delays, at a fixed 3 cycles and behind DRAM.

Mutation check: 38 of 38 caught with assertions on, and 38 of 38 with them off. The 3 new counter mutants were all caught by the cycle formula check in the slow-memory tests.

### Benchmarks behind DRAM (`make dram`)

CPI split into 1 per instruction plus cycles per instruction lost to each cause. The formula held exactly on all 18 runs. Load-use stalls were 0 on every run, so that column is left out.

10-cycle DRAM:

| Benchmark | Cycles | CPI | + redirects | + fetch stalls | + data stalls |
|---|---:|---:|---:|---:|---:|
| seq_sum | 402,160 | 16.234 | 0.498 | 10.247 | 4.488 |
| stride | 461,952 | 16.581 | 0.461 | 9.641 | 5.479 |
| ptr_chase | 357,019 | 16.234 | 0.399 | 9.359 | 5.476 |
| matmul | 1,485,680 | 14.265 | 0.418 | 11.111 | 1.735 |
| small_loop | 408,322 | 12.389 | 0.251 | 11.118 | 0.020 |
| big_loop | 274,124 | 11.041 | 0.005 | 10.011 | 0.025 |

20-cycle DRAM:

| Benchmark | Cycles | CPI | + redirects | + fetch stalls | + data stalls |
|---|---:|---:|---:|---:|---:|
| seq_sum | 773,370 | 31.218 | 0.498 | 20.246 | 9.473 |
| stride | 889,612 | 31.932 | 0.461 | 18.905 | 11.565 |
| ptr_chase | 687,659 | 31.269 | 0.399 | 18.310 | 11.559 |
| matmul | 2,845,420 | 27.321 | 0.418 | 22.239 | 3.663 |
| small_loop | 779,552 | 23.652 | 0.251 | 22.360 | 0.041 |
| big_loop | 523,354 | 21.080 | 0.005 | 20.023 | 0.052 |

50-cycle DRAM:

| Benchmark | Cycles | CPI | + redirects | + fetch stalls | + data stalls |
|---|---:|---:|---:|---:|---:|
| seq_sum | 1,887,000 | 76.172 | 0.498 | 50.244 | 24.429 |
| stride | 2,172,592 | 77.982 | 0.461 | 46.698 | 29.823 |
| ptr_chase | 1,679,579 | 76.372 | 0.399 | 45.165 | 29.809 |
| matmul | 6,924,640 | 66.488 | 0.418 | 55.624 | 9.446 |
| small_loop | 1,893,242 | 57.442 | 0.251 | 56.087 | 0.105 |
| big_loop | 1,271,044 | 51.196 | 0.005 | 50.059 | 0.132 |

What the numbers say:

- Without caches, fetch dominates. Every instruction waits about one DRAM latency to be fetched, so CPI is close to L + 1 plus whatever data stalls add. big_loop, with almost no branches or data accesses, is 11.0, 21.1 and 51.2 at L = 10, 20 and 50.
- small_loop loses about 2.3 more fetch cycles per instruction than big_loop at L = 20. At each loop branch the fetch already in flight for the fall-through path has to finish and be thrown away before the target can be fetched. That is the cost of discarding instead of cancelling.
- Each data access costs close to twice the latency: seq_sum loses 9.47 cycles per instruction at L = 20 with 0.25 memory accesses per instruction, about 38 cycles each. With one channel, a load usually arrives while the next fetch is already being served, and waits for it.
- The access pattern still makes no difference: seq_sum, stride and ptr_chase all land near the same CPI, because without a cache every access costs the same. That changes with a cache.
- Load-use stalls disappear behind slow memory. Fetch bubbles separate every instruction from the next, so an instruction never sits right behind the load it depends on.
- The redirect column is the same as at zero latency, as it should be: each redirect still flushes two slots, and any extra fetch time goes in the fetch column.

## Ready/valid memory ports on the pipeline (2026-12-25)

The pipeline's instruction and data ports now use a request/response handshake, so memory can take any number of cycles. Run on the GitHub Actions `ubuntu-24.04` runner with the same tool versions as the benchmark baseline below. The local rerun is in the WSL2 section above. This handshake has since been replaced (see the memory system section at the top).

### Lint and regression

`make lint`: no warnings, no errors, for both cores.

`make coverage`: 415 passed, 0 failed. That is the 285 from before plus 130 runs of the pipeline with slow memory:

| Group | Runs |
|---|---:|
| Directed programs and sort.c with random memory delays, 10 seeds each | 70 |
| Random programs with random memory delays | 30 |
| Trap programs with random memory delays | 17 |
| Benchmarks with random memory delays | 6 |
| Directed programs and sort.c with a fixed 3-cycle memory | 7 |

### Zero latency changes nothing

With memory answering in the same cycle, the `make cpi` output (every directed program, sort.c, the random-program totals and all six benchmarks) is identical to the run before the change, cycle for cycle. So the handshake only added the ability to wait.

### How much the random delays slow things down

One seed per benchmark, from `make cpi` after the regression. The delays are random, so these show the tests really made the core wait, not how fast any real memory would be.

| Benchmark | Zero-latency cycles | Random-latency cycles | Slowdown |
|---|---:|---:|---:|
| seq_sum | 37,146 | 97,259 | 2.62x |
| stride | 40,742 | 109,162 | 2.68x |
| ptr_chase | 30,787 | 83,100 | 2.70x |
| matmul | 147,749 | 375,925 | 2.54x |
| small_loop | 41,247 | 105,735 | 2.56x |
| big_loop | 24,981 | 68,276 | 2.73x |

### Mutation check

35 of 35 caught with assertions on, and 35 of 35 with assertions off (`CF_NO_ASSERT=1`). Both runs were in CI, started by the `mutation` label on the pull request.

The eight new handshake mutants were all first caught by a slow-memory test (`test_latency_program`), never by a zero-latency one. That is expected: at zero latency the logic they break never runs.

| Handshake mutant | First caught by |
|---|---|
| PC moves while a fetch is outstanding | latency alu |
| stale fetch used after a redirect | latency branch |
| fetch ignores req_ready | latency alu |
| MEM/WB not bubbled while MEM waits | latency mem |
| EX/MEM not frozen while MEM waits | latency mem |
| frozen EX keeps a stale operand | latency sort |
| IF/ID keeps moving while MEM waits | latency mem |
| load leaves MEM before its response | latency mem |

### Synthesis (`make synth`, pipeline core only)

| | Before | After |
|---|---:|---:|
| Generic cells | 8,503 | 9,146 |
| iCE40 SB_LUT4 | 3,285 | 3,565 |
| iCE40 flip-flops (all SB_DFF* types) | 1,720 | 1,759 |

The extra logic is the fetch state machine, its address register and the freeze muxes on every pipeline register.

## Memory benchmarks: baseline before the memory system (2026-12-25)

Six C programs in `benchmarks/` that each stress memory in a known way. This run sets the baseline: memory still answers in zero cycles, so every cycle the pipeline loses here is a load-use stall or a branch redirect. Once memory has latency, the same programs show what memory costs.

Run on the GitHub Actions `ubuntu-24.04` runner by the CI workflow (`make coverage`, then `make cpi`), not on my laptop yet. Verilator 5.020, riscv64-unknown-elf-gcc 13.2.0, cocotb 1.9.2.

Regression: 285 passed, 0 failed. That is the 273 from milestone 2 plus the six benchmarks on each core.

| Benchmark | What it does | Instructions | Loads | Stores | Load-use stalls | Redirects | Pipeline cycles | Pipeline CPI |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| seq_sum | sums a 4 KB array in order, 4 passes | 24,773 | 4,127 | 2,080 | 23 | 6,173 | 37,146 | 1.499 |
| stride | adds to one word every 64 bytes of 16 KB, 8 passes | 27,860 | 2,334 | 6,175 | 22 | 6,428 | 40,742 | 1.462 |
| ptr_chase | follows a scrambled linked list over 8 KB, 8 laps | 21,992 | 4,129 | 2,594 | 25 | 4,383 | 30,787 | 1.400 |
| matmul | 16 x 16 integer matrix multiply, shift-and-add multiply | 104,149 | 8,490 | 1,579 | 22 | 21,787 | 147,749 | 1.419 |
| small_loop | 4,096 xorshift steps, one per loop trip | 32,959 | 35 | 35 | 26 | 4,129 | 41,247 | 1.251 |
| big_loop | the same 4,096 steps, 128 per loop trip | 24,827 | 33 | 33 | 24 | 63 | 24,981 | 1.006 |

The single-cycle core takes exactly one cycle per instruction on all six. Every pipeline row satisfies cycles = instructions + 4 + load-use stalls + 2 x redirects, which `cpi_report.py` now checks for each benchmark.

What the numbers say:

- Redirects are nearly all of the lost cycles. Each taken loop branch costs 2 cycles, so a short loop body pays a lot: small_loop runs 8 instructions per trip plus 2 redirect cycles, which is CPI 1.25.
- big_loop does the same work as small_loop with 25% fewer instructions and 39% fewer cycles, because unrolling removes almost every loop branch. With an instruction cache smaller than its 3 KB body, that should reverse.
- Load-use stalls are about 25 per program, and that count is about the same in all six, so it looks like the shared start-up and console code, not the kernels. That means ptr_chase gets none in its main loop even though each load depends on the last one. The likely reason is that GCC puts another instruction between the load of `next` and its use; checking that in `build/programs/ptr_chase.dis` is still to do.
- The store counts include the start-up code clearing `.bss`: 4,096 of stride's 6,175 stores are crt0 zeroing its 16 KB array.
- With zero-latency memory, the access pattern makes no difference yet: stride and seq_sum land within 0.04 CPI of each other.

## Milestone 2: five-stage pipeline (2026-12-13)

Same machine and tool versions as the milestone 1 run below. All commands below were run after the pipeline was added, so the milestone 1 numbers in this section supersede the older ones further down where they differ.

### Lint

`make lint` runs Verilator `-Wall --assert` on the SoC with each core (`PIPELINED=0` and `PIPELINED=1`), RTL plus both assertion files: no warnings, no errors.

### Regression (`make coverage`)

273 passed, 0 failed, in 1 min 55 s wall time (includes building both cores with coverage instrumentation).

| Group | Per core | Both cores |
|---|---:|---:|
| Directed assembly (alu, branch, jump, mem, upper, hazards) | 6 | 12 |
| C program (sort.c) | 1 | 2 |
| Trap tests (now with a store in the shadow of each fault, and two misaligned stores aimed at the console) | 17 | 34 |
| EBREAK halt, not-taken misaligned branch | 2 | 4 |
| Constrained-random, seeds 0 to 99 | 100 | 200 |
| Constrained-random with misaligned accesses, 10 seeds | 10 | 20 |
| ALU unit test | | 1 |
| Total | | 273 |

### Cycles per instruction (`make cpi`)

| Program | Instructions | Single-cycle cycles | Single-cycle CPI | Pipeline cycles | Pipeline CPI | Load-use stalls | Redirects |
|---|---:|---:|---:|---:|---:|---:|---:|
| alu.S | 164 | 164 | 1.000 | 168 | 1.024 | 0 | 0 |
| branch.S | 66 | 66 | 1.000 | 100 | 1.515 | 0 | 15 |
| jump.S | 44 | 44 | 1.000 | 64 | 1.455 | 0 | 8 |
| mem.S | 106 | 106 | 1.000 | 110 | 1.038 | 0 | 0 |
| upper.S | 48 | 48 | 1.000 | 52 | 1.083 | 0 | 0 |
| hazards.S | 142 | 142 | 1.000 | 176 | 1.239 | 10 | 10 |
| sort.c (`-O2`) | 848 | 848 | 1.000 | 1,162 | 1.370 | 20 | 145 |

Across all 106 programs that halt normally (the table plus the 100 random programs, 41,628 instructions in total): single-cycle CPI 1.000, pipeline CPI 1.162.

Every pipeline row satisfies cycles = instructions + 4 + stalls + 2 x redirects. The 4 is the pipeline fill. Cycles are counted from reset release to the cycle the last instruction retires.

CPI alone does not say which core is faster. That needs the clock period of each after place and route, which has not been measured.

### Coverage

| | Single-cycle | Pipeline |
|---|---|---|
| Functional bins | 181 / 181 | 181 / 181 |
| Verilator line + toggle | 340 / 353 (96%) | 441 / 454 (97%) |

The uncovered points are the same kind as before: default branches of complete case statements, the inlined `f3_to_alu` function, the `initial` block in `cf_mem`, and the `trap_cause` port. The last one is now explained: trap causes are 0, 2, 4 and 6, so bit 3 of `trap_cause` never toggles. That confirms the earlier guess about the declaration line.

The functional coverage bins are the same for both cores and do not yet include pipeline-specific events (forwarding path used, stall, flush). Those are counted by the testbench but are not bins yet; see VERIFICATION_PLAN.md.

### Mutation check

27 of 27 mutants caught: the 13 from milestone 1 plus 14 aimed at the pipeline.

| Pipeline mutant | Caught by |
|---|---|
| no EX/MEM forwarding for rs1 | pipe alu |
| no EX/MEM forwarding for rs2 | pipe alu |
| no MEM/WB forwarding for rs1 | pipe branch |
| no MEM/WB forwarding for rs2 | pipe upper |
| forwarding priority swapped | pipe jump |
| forwarding from x0 | pipe hazards |
| no WB to ID bypass | pipe alu |
| no load-use stall | pipe hazards |
| load-use stall ignores rs2 | pipe hazards |
| no flush on redirect | pipe branch |
| flush leaves ID/EX valid | pipe alu |
| fetch keeps going after a halt or trap | pipe alu |
| trapping store reaches memory (both gates removed) | trap store_sw_misaligned_console |
| branch target computed from the wrong PC | pipe branch |

Removing only one of the two store gates is an equivalent mutant; the other gate still blocks the store. The first version of the trapping-store mutant survived for a different reason too: no test could see a store that should not have happened. Two trap tests now aim the misaligned store at the console, and every trap test has a console store right after the fault.

The full mutation run was interrupted after 20 mutants. The remaining 7 were rerun one at a time with `--only`. The interrupted run left one RTL file mutated; it was found and restored before any other result was taken, and the script now keeps a backup and restores it automatically.

#### With assertions disabled (2026-12-24)

`CF_NO_ASSERT=1` builds the simulation without the SystemVerilog assertions, so only the cocotb testbench can catch a bug. The first run this way caught 26 of 27. "Fetch keeps going after a halt or trap" survived because only the assertion `a_stop_fetch` was looking for it. The wrong-path instructions never execute, so the retirement trace is unchanged.

The testbench now also checks the PC at halt: it may be at most 8 bytes past the last instruction, which is how far the pipeline has already fetched. With that check the testbench alone catches 27 of 27:

| Caught by | Mutants |
|---|---:|
| Per-instruction comparison with the reference model | 24 |
| Console output compared with the reference model at the end of the run (trapping store) | 1 |
| Post-halt checks: PC moves while halted (halt not sticky), PC too far past the last instruction (fetch keeps going) | 2 |

### Synthesis (`make synth`, cores only, no memories, no place and route)

| | Single-cycle | Pipeline |
|---|---:|---:|
| Generic cells | 6,425 | 8,503 |
| iCE40 SB_LUT4 | 3,068 | 3,285 |
| iCE40 SB_CARRY | 154 | 182 |
| iCE40 flip-flops (all SB_DFF* types) | 1,057 | 1,720 |

The single-cycle numbers are slightly lower than the milestone 1 run (6,447 cells, 3,079 LUTs) because its port list changed (`ret_trap`, debug outputs) when it was made to share the SoC. The pipeline has 663 more flip-flops, which is roughly the size of its four stage registers.

## Milestone 1 results

These are the numbers from 2026-12-10, before the pipeline existed. They describe the single-cycle core as it was then.

### Run environment (2026-12-10)

Linux, Ubuntu 24.04.5. Not yet rerun on a local machine.

| Tool | Version |
|---|---|
| Verilator | 5.020 (Ubuntu package) |
| cocotb | 1.9.2 |
| Python | 3.13 |
| riscv64-unknown-elf-gcc | 13.2.0 (Ubuntu package), used with `-march=rv32i -mabi=ilp32` |
| Yosys (synthesis) | 0.71 via `yowasp-yosys` (pip), using the `read_slang` frontend |
| Yosys (Ubuntu package) | 0.33, installed but cannot parse the RTL (no support for `module m import pkg::*;`) |
| GTKWave | not installed on that machine (GUI tool) |

### Lint

`make lint` (Verilator `--lint-only -Wall --assert`, RTL plus SVA): no warnings, no errors.

### Regression (`make coverage`, milestone 1, single-cycle core)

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

#### Cycles and instructions (directed and C programs)

| Program | Instructions retired | CPI |
|---|---:|---:|
| alu.S | 164 | 1.0 |
| branch.S | 66 | 1.0 |
| jump.S | 44 | 1.0 |
| mem.S | 106 | 1.0 |
| upper.S | 48 | 1.0 |
| sort.c (`-O2`) | 848 | 1.0 |

CPI is 1.0 by construction in a single-cycle core; the testbench confirmed one retirement per cycle (`a_progress` assertion and the retired count). The testbench log reports one more cycle than instructions because it counts the cycle in which it observes the halt.

### Coverage

#### Functional coverage (`build/coverage/functional_coverage.md`)

181 of 181 bins hit (100%), merged over 133 core-level runs. Bin definitions are in `verification/lib/coverage_model.py`. This measures what the stimulus exercised; see VERIFICATION_PLAN.md for what it does not cover.

#### Verilator code coverage (line + toggle, merged with `verilator_coverage`)

333 of 346 points (96.0%). The 13 uncovered points, from `build/coverage/annotated/`:

| Location | Why it is not covered |
|---|---|
| `cf_decoder.sv` lines 41 to 48, function `f3_to_alu` | Probably because Verilator inlines function bodies, so the function's own lines are never counted. Every case is exercised: all ALU mnemonics have functional coverage hits. |
| `cf_alu.sv` default branch | Unreachable: all 10 enum values have explicit cases |
| `cf_imm_gen.sv` default branch | Unreachable: all 5 enum values have explicit cases |
| `cf_mem.sv` plusarg and `$readmemh` lines | Execute at time 0 in an `initial` block; appear to be counted before coverage collection starts. Not investigated further. |
| `cf_core_sc.sv` declaration of `trap_now_cause` | Reported on a declaration line; likely a toggle point on the upper bits. Not investigated further. |

The function-inlining, `initial` block, and declaration-line explanations are guesses and should be checked.

### Mutation check (`make mutation`)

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

### Assertion sanity check

A deliberately false property (`pc == 0`) was added temporarily. The simulation stopped with `Assertion failed in cf_soc_sc.u_core.u_sva.a_bogus` (the SoC was still called `cf_soc_sc` then) and the test failed. This shows that SVA failures abort the run. It does not show that each real property can fire; that is still an open item in PROJECT_STATUS.md.

### Synthesis (`make synth`, core only, no memories)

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
- Fmax of either core, so no wall-clock comparison between them
- Docker image build (the Dockerfile is untested)
