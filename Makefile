# CoreForge top-level Makefile. Run `make help` for the list of targets.

PYTEST  ?= python3 -m pytest
YOSYS   ?= yowasp-yosys
RTL     := $(shell cat scripts/rtl_files.txt)
SVA     := verification/sva/cf_core_sc_sva.sv verification/sva/cf_core_pipe_sva.sv

help:
	@echo "make lint        Verilator lint (-Wall) of the RTL and assertions"
	@echo "make programs    assemble/compile the directed test programs"
	@echo "make test        full regression on both cores (directed, trap, random, ALU unit)"
	@echo "make cpi         CPI per program from the last regression, both cores"
	@echo "make dram        pipeline CPI split by cause at DRAM latency 10, 20 and 50"
	@echo "make latency     random-latency memory, 100 seeds per program (10 for matmul), four builds"
	@echo "make sweep       benchmarks across cache and DRAM settings, writes benchmarks/results/ and the chart"
	@echo "make bench       memory benchmarks only, then the CPI report"
	@echo "make quick       directed + trap tests only (about 10 s)"
	@echo "make coverage    regression with code coverage, then coverage reports"
	@echo "make waves T=mem CORE=pipe   one directed test or benchmark with a VCD dump (CORE=sc or pipe)"
	@echo "make synth       Yosys logic synthesis of both cores (generic + iCE40)"
	@echo "make mutation    inject known bugs and check the tests catch them"
	@echo "make iss T=mem   run a program on the Python reference model only"
	@echo "make clean       delete build/"

LINT := verilator --lint-only -Wall --assert --top-module cf_soc
CACHES := -GICACHE_BYTES=1024 -GDCACHE_BYTES=1024 -GSHARED_PORT=1
lint:
	$(LINT) -GPIPELINED=0 $(RTL) $(SVA)
	$(LINT) -GPIPELINED=1 $(RTL) $(SVA)
	$(LINT) -GPIPELINED=1 -GEXT_MEM=1 $(RTL) $(SVA)
	$(LINT) -GPIPELINED=1 $(CACHES) -GMEM_LATENCY=3 $(RTL) $(SVA)
	$(LINT) -GPIPELINED=1 $(CACHES) -GWRITE_BACK=1 -GEXT_MEM=1 $(RTL) $(SVA)

programs:
	$(MAKE) -s -C verification/programs

test: programs
	cd verification/cocotb && $(PYTEST) -q

quick: programs
	cd verification/cocotb && $(PYTEST) -q -k "directed or c_sort or trap or ebreak or branch_not"

coverage: programs
	rm -rf build/sim
	cd verification/cocotb && CF_CODE_COVERAGE=1 $(PYTEST) -q
	python3 scripts/coverage_report.py

bench: programs
	cd verification/cocotb && $(PYTEST) -q -k bench
	python3 scripts/cpi_report.py

T ?= mem
CORE ?= pipe
BENCHMARKS := $(basename $(notdir $(wildcard benchmarks/*.c)))
WAVE_DIR = build/sim/$(CORE)/$(if $(filter $(T),$(BENCHMARKS)),bench,directed)_$(T)
waves: programs
	cd verification/cocotb && CF_WAVES=1 $(PYTEST) -q -k "(directed or bench) and $(T) and $(CORE)"
	@echo "waveform: $(WAVE_DIR)/dump.vcd  (open with: gtkwave $(WAVE_DIR)/dump.vcd)"

synth:
	mkdir -p build/synth
	$(YOSYS) -q -s synthesis/yosys/synth_core_sc.ys
	$(YOSYS) -q -s synthesis/yosys/synth_core_sc_ice40.ys
	$(YOSYS) -q -s synthesis/yosys/synth_core_pipe.ys
	$(YOSYS) -q -s synthesis/yosys/synth_core_pipe_ice40.ys
	@cat build/synth/core_*_stat.txt

cpi:
	python3 scripts/cpi_report.py

dram: programs
	cd verification/cocotb && CF_DRAM_LATENCIES=10,20,50 $(PYTEST) -q -k test_dram
	python3 scripts/cpi_report.py

latency: programs
	cd verification/cocotb && CF_LATENCY_SEEDS=100 $(PYTEST) -q -k test_latency

sweep: programs
	python3 scripts/sweep.py
	python3 scripts/plot_cpi.py

mutation: programs
	python3 scripts/mutation_smoke.py

iss: programs
	python3 scripts/run_iss.py build/programs/$(T).hex

clean:
	rm -rf build

.PHONY: help lint programs test quick coverage bench waves synth mutation iss cpi dram latency sweep clean
