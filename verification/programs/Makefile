# Builds every directed test program into build/programs/<name>.hex
#   asm/*.S  -> assembled stand-alone (no C runtime)
#   c/*.c    -> linked with firmware/common/crt0.S
#   ../../benchmarks/*.c -> memory benchmarks, linked with crt0.S the same way
#
# The Ubuntu/Debian package is riscv64-unknown-elf-*; it builds RV32 code with
# -march=rv32i -mabi=ilp32. Override CROSS for a riscv32 toolchain.

ROOT    := $(abspath ../..)
CROSS   ?= riscv64-unknown-elf-
CC      := $(CROSS)gcc
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
OUT     := $(ROOT)/build/programs

ARCH    := -march=rv32i -mabi=ilp32
COMMON  := $(ARCH) -Wl,--no-warn-rwx-segments -nostdlib -nostartfiles -static -T $(ROOT)/firmware/common/link.ld
CFLAGS  := $(COMMON) -O2 -ffreestanding -I$(ROOT)/firmware/common
ASFLAGS := $(COMMON) -I$(CURDIR)/asm

# GCC may turn a plain loop into a call to memset or memcpy, which doesn't
# exist here (-nostdlib). The benchmarks have such loops, so turn that off.
BENCH_CFLAGS := $(CFLAGS) -fno-tree-loop-distribute-patterns

ASM_SRCS   := $(wildcard asm/*.S)
C_SRCS     := $(wildcard c/*.c)
BENCH_SRCS := $(wildcard $(ROOT)/benchmarks/*.c)
HEXES      := $(patsubst asm/%.S,$(OUT)/%.hex,$(ASM_SRCS)) \
              $(patsubst c/%.c,$(OUT)/%.hex,$(C_SRCS)) \
              $(patsubst $(ROOT)/benchmarks/%.c,$(OUT)/%.hex,$(BENCH_SRCS))

all: $(HEXES)

$(OUT)/%.elf: asm/%.S asm/test_macros.h | $(OUT)
	$(CC) $(ASFLAGS) -o $@ $<

$(OUT)/%.elf: c/%.c $(ROOT)/firmware/common/crt0.S | $(OUT)
	$(CC) $(CFLAGS) -o $@ $(ROOT)/firmware/common/crt0.S $<

$(OUT)/%.elf: $(ROOT)/benchmarks/%.c $(ROOT)/benchmarks/bench.h $(ROOT)/firmware/common/crt0.S | $(OUT)
	$(CC) $(BENCH_CFLAGS) -o $@ $(ROOT)/firmware/common/crt0.S $<

$(OUT)/%.hex: $(OUT)/%.elf
	$(OBJCOPY) -O binary $< $(OUT)/$*.bin
	$(OBJDUMP) -d $< > $(OUT)/$*.dis
	python3 $(ROOT)/scripts/bin2hex.py $(OUT)/$*.bin $@

$(OUT):
	mkdir -p $@

clean:
	rm -rf $(OUT)

.PHONY: all clean
.SECONDARY:
