# CoreForge top-level Makefile. Run `make help` for the list of targets.

PYTEST  ?= python3 -m pytest
YOSYS   ?= yowasp-yosys
RTL     := $(shell cat scripts/rtl_files.txt)
SVA     := verification/sva/cf_core_sc_sva.sv

help:
	@echo "make lint        Verilator lint (-Wall) of the RTL and assertions"
	@echo "make programs    assemble/compile the directed test programs"
	@echo "make test        full regression (directed, trap, random, ALU unit)"
	@echo "make quick       directed + trap tests only (about 10 s)"
	@echo "make coverage    regression with code coverage, then coverage reports"
	@echo "make waves T=mem run one directed test with a VCD waveform dump"
	@echo "make synth       Yosys logic synthesis of the core (generic + iCE40)"
	@echo "make mutation    inject known bugs and check the tests catch them"
	@echo "make iss T=mem   run a program on the Python reference model only"
	@echo "make clean       delete build/"

lint:
	verilator --lint-only -Wall --assert --top-module cf_soc_sc $(RTL) $(SVA)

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

T ?= mem
waves: programs
	cd verification/cocotb && CF_WAVES=1 $(PYTEST) -q -k "directed and $(T)"
	@echo "waveform: build/sim/directed_$(T)/dump.vcd  (open with: gtkwave build/sim/directed_$(T)/dump.vcd)"

synth:
	mkdir -p build/synth
	$(YOSYS) -q -s synthesis/yosys/synth_core_sc.ys
	$(YOSYS) -q -s synthesis/yosys/synth_core_sc_ice40.ys
	@cat build/synth/core_sc_generic_stat.txt build/synth/core_sc_ice40_stat.txt

mutation: programs
	python3 scripts/mutation_smoke.py

iss: programs
	python3 scripts/run_iss.py build/programs/$(T).hex

clean:
	rm -rf build

.PHONY: help lint programs test quick coverage waves synth mutation iss clean
