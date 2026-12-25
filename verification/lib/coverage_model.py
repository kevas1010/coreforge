"""Functional coverage model for the RV32I core.

Each bin is one behaviour the verification plan says must be exercised at
least once (docs/VERIFICATION_PLAN.md, section "Coverage requirements").
Testbenches call `sample()` with every retired instruction; the regression
merges the per-run JSON files and reports hit and missed bins.

Bins are counted from the reference model's view of the instruction, so they
measure what the stimulus exercised, independent of what the RTL did.
"""

from __future__ import annotations

import json
from collections import Counter
from pathlib import Path

MNEMONICS = [
    "lui", "auipc", "jal", "jalr",
    "beq", "bne", "blt", "bge", "bltu", "bgeu",
    "lb", "lh", "lw", "lbu", "lhu", "sb", "sh", "sw",
    "addi", "slti", "sltiu", "xori", "ori", "andi", "slli", "srli", "srai",
    "add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and",
    "fence", "ecall", "ebreak",
]
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
LOADS = {"lb": 1, "lh": 2, "lw": 4, "lbu": 1, "lhu": 2}
STORES = {"sb": 1, "sh": 2, "sw": 4}
TRAPS = {0: "insn_misaligned", 2: "illegal_insn", 4: "load_misaligned", 6: "store_misaligned"}


def all_bins() -> list[str]:
    bins = [f"insn.{m}" for m in MNEMONICS]
    bins += [f"branch.{b}.{t}" for b in BRANCHES for t in ("taken", "not_taken")]
    for name, size in {**LOADS, **STORES}.items():
        bins += [f"mem.{name}.offset{o}" for o in range(0, 4, size)]
    bins += [f"rd.x{r}" for r in range(32)]
    bins += [f"rs1.x{r}" for r in range(32)]
    bins += [f"rs2.x{r}" for r in range(32)]
    bins += ["hazard.rd_eq_rs1", "special.write_x0_dropped", "special.jalr_lsb_set",
             "special.backward_branch_taken", "special.load_sign_negative",
             "special.shift_by_zero", "special.shift_by_31",
             "special.add_overflow", "special.sub_underflow"]
    bins += [f"trap.{name}" for name in TRAPS.values()]
    return bins


class Coverage:
    def __init__(self) -> None:
        self.hits: Counter[str] = Counter()

    def sample(self, r, regs_before: list[int]) -> None:
        """r is a reference_model Retire; regs_before is the register file
        before the instruction executed."""
        m = r.mnemonic
        insn = r.insn
        opcode = insn & 0x7F
        rd = (insn >> 7) & 0x1F
        rs1 = (insn >> 15) & 0x1F
        rs2 = (insn >> 20) & 0x1F
        a = regs_before[rs1] if rs1 else 0
        b = regs_before[rs2] if rs2 else 0

        self.hits[f"insn.{m}"] += 1
        has_rd = opcode not in (0b1100011, 0b0100011, 0b0001111, 0b1110011)
        has_rs1 = opcode not in (0b0110111, 0b0010111, 0b1101111, 0b0001111, 0b1110011)
        has_rs2 = opcode in (0b0110011, 0b0100011, 0b1100011)
        if has_rd:
            self.hits[f"rd.x{rd}"] += 1
            if rd == 0:
                self.hits["special.write_x0_dropped"] += 1
            if has_rs1 and rd == rs1 and rd != 0:
                self.hits["hazard.rd_eq_rs1"] += 1
        if has_rs1:
            self.hits[f"rs1.x{rs1}"] += 1
        if has_rs2:
            self.hits[f"rs2.x{rs2}"] += 1

        if m in BRANCHES:
            self.hits[f"branch.{m}.{'taken' if r.branch_taken else 'not_taken'}"] += 1
            if r.branch_taken and r.next_pc < r.pc:
                self.hits["special.backward_branch_taken"] += 1
        if m in LOADS or m in STORES:
            self.hits[f"mem.{m}.offset{r.mem_addr & 3}"] += 1
        if m in ("lb", "lh") and r.rd and (r.rd_wdata >> 31):
            self.hits["special.load_sign_negative"] += 1
        if m == "jalr":
            imm = insn >> 20
            if imm & 0x800:
                imm -= 0x1000
            if (a + imm) & 1:
                self.hits["special.jalr_lsb_set"] += 1
        if m in ("sll", "srl", "sra", "slli", "srli", "srai"):
            sh = (b if m in ("sll", "srl", "sra") else rs2) & 0x1F
            if sh == 0:
                self.hits["special.shift_by_zero"] += 1
            if sh == 31:
                self.hits["special.shift_by_31"] += 1
        if m == "add":
            sa, sb = _s(a), _s(b)
            if not -(1 << 31) <= sa + sb < (1 << 31):
                self.hits["special.add_overflow"] += 1
        if m == "sub":
            sa, sb = _s(a), _s(b)
            if not -(1 << 31) <= sa - sb < (1 << 31):
                self.hits["special.sub_underflow"] += 1

    def sample_trap(self, cause: int) -> None:
        self.hits[f"trap.{TRAPS[cause]}"] += 1

    def save(self, path: str | Path) -> None:
        Path(path).write_text(json.dumps(dict(self.hits), indent=1, sort_keys=True))


def _s(v: int) -> int:
    return v - (1 << 32) if v >> 31 else v


def merge(paths) -> Counter:
    total: Counter[str] = Counter()
    for p in paths:
        total.update(json.loads(Path(p).read_text()))
    return total


def report(total: Counter) -> tuple[str, int, int]:
    bins = all_bins()
    hit = [b for b in bins if total.get(b, 0) > 0]
    missed = [b for b in bins if total.get(b, 0) == 0]
    lines = ["# Functional coverage report", "",
             f"Bins hit: {len(hit)} / {len(bins)} ({100.0 * len(hit) / len(bins):.1f}%)", ""]
    if missed:
        lines += ["## Missed bins", ""] + [f"- `{b}`" for b in missed] + [""]
    lines += ["## All bins", "", "| bin | hits |", "|---|---:|"]
    lines += [f"| `{b}` | {total.get(b, 0)} |" for b in bins]
    return "\n".join(lines) + "\n", len(hit), len(bins)
