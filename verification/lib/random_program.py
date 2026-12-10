"""Constrained-random RV32I program generator.

Produces straight-line code with forward-only branches and jumps, so every
program terminates. The constraints:

  * x31 holds DATA_BASE for the whole program and is never a destination, so
    every load/store hits a known 4 KiB data window.
  * x30 is the JALR scratch register. It is loaded with an absolute target
    right before each JALR.
  * Branch and JAL targets skip forward 1 to MAX_SKIP instructions.
  * Load/store offsets are aligned to the access width unless the caller asks
    for misaligned accesses (used by the trap tests).
  * The program ends with ECALL.

The same seed always gives the same program, so any failure can be replayed.
"""

from __future__ import annotations

import random

from rv32i_enc import (BRANCHES, ECALL, FENCE, I_OPS, LOADS, R_OPS, SHIFT_I_OPS,
                       STORES, alu_i, alu_r, auipc, branch, jal, jalr, li, load,
                       lui, shift_i, store)

DATA_BASE = 0x8000          # middle of RAM, well away from code
DATA_WINDOW = 2048          # offsets from x31 stay in [-2048, 2047]
MAX_SKIP = 4
BASE_REG = 31
JALR_REG = 30

INTERESTING = [0, 1, 2, 0x7FF, 0x800, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF,
               0xFFFF_F800, 0x5555_5555, 0xAAAA_AAAA, 31, 32, 0x1F, 0xFFFF, 0x10000]


def _reg(rng: random.Random, allow_x0: bool = True) -> int:
    lo = 0 if allow_x0 else 1
    # Bias toward a small register pool so values get reused (more hazards
    # once the core is pipelined) while still touching every register.
    # x30/x31 are reserved as destinations but are fine to read.
    if rng.random() < 0.6:
        return rng.randint(lo, 7)
    return rng.randint(lo, 31)


def _rd(rng: random.Random) -> int:
    # x0 as destination on purpose about 5% of the time.
    return 0 if rng.random() < 0.05 else rng.randint(1, 29)


def _imm12(rng: random.Random) -> int:
    choice = rng.random()
    if choice < 0.2:
        return rng.choice([0, 1, -1, 2047, -2048, 0x7F, -0x80])
    return rng.randint(-2048, 2047)


def generate(seed: int, length: int = 300, misaligned: bool = False) -> list[int]:
    rng = random.Random(seed)
    prog: list[int] = []

    # Prologue: base register, then random/interesting values in x1..x29.
    prog += li(BASE_REG, DATA_BASE)
    for r in range(1, 30):
        val = rng.choice(INTERESTING) if rng.random() < 0.4 else rng.getrandbits(32)
        prog += li(r, val)

    weights = {
        "r": 25, "i": 20, "shift_i": 8, "lui": 4, "auipc": 3, "load": 14,
        "store": 12, "branch": 10, "jal": 2, "jalr": 2, "fence": 1,
    }
    kinds = list(weights)
    w = [weights[k] for k in kinds]

    body: list[list[int]] = []          # groups, so skips never split a li pair
    while len(body) < length:
        kind = rng.choices(kinds, w)[0]
        rd = _rd(rng)
        if kind == "r":
            body.append([alu_r(rng.choice(list(R_OPS)), rd, _reg(rng), _reg(rng))])
        elif kind == "i":
            body.append([alu_i(rng.choice(list(I_OPS)), rd, _reg(rng), _imm12(rng))])
        elif kind == "shift_i":
            body.append([shift_i(rng.choice(list(SHIFT_I_OPS)), rd, _reg(rng),
                                 rng.choice([0, 1, 31, rng.randint(0, 31)]))])
        elif kind == "lui":
            body.append([lui(rd, rng.getrandbits(20))])
        elif kind == "auipc":
            body.append([auipc(rd, rng.getrandbits(20))])
        elif kind in ("load", "store"):
            table = LOADS if kind == "load" else STORES
            name = rng.choice(list(table))
            size = {"b": 1, "h": 2, "w": 4}[name[1]]
            off = rng.randint(-DATA_WINDOW // size, DATA_WINDOW // size - 1) * size
            if misaligned and size > 1 and rng.random() < 0.5:
                off += rng.randint(1, size - 1)
                off = min(off, 2047)
            if kind == "load":
                body.append([load(name, rd, BASE_REG, off)])
            else:
                body.append([store(name, _reg(rng), BASE_REG, off)])
        elif kind == "branch":
            body.append(["BRANCH", rng.choice(list(BRANCHES)), _reg(rng), _reg(rng),
                         rng.randint(1, MAX_SKIP)])
        elif kind == "jal":
            body.append(["JAL", rd, rng.randint(1, MAX_SKIP)])
        elif kind == "jalr":
            body.append(["JALR", rd, rng.randint(1, MAX_SKIP)])
        elif kind == "fence":
            body.append([FENCE])

    # Resolve forward targets. Each group's address is known once earlier
    # groups are laid out; placeholders are fixed sizes (1 word for branch/jal,
    # 3 words for jalr = li pair + jalr).
    sizes = [3 if g[0] == "JALR" else 1 for g in body]
    addrs = []
    pc = 4 * len(prog)
    for s in sizes:
        addrs.append(pc)
        pc += 4 * s
    end_pc = pc                                  # address of the final ECALL
    group_start = addrs + [end_pc]

    for i, g in enumerate(body):
        if g[0] == "BRANCH":
            _, name, rs1, rs2, skip = g
            target = group_start[min(i + 1 + skip, len(body))]
            prog.append(branch(name, rs1, rs2, target - addrs[i]))
        elif g[0] == "JAL":
            _, rd, skip = g
            target = group_start[min(i + 1 + skip, len(body))]
            prog.append(jal(rd, target - addrs[i]))
        elif g[0] == "JALR":
            _, rd, skip = g
            target = group_start[min(i + 1 + skip, len(body))]
            # Set the LSB sometimes: JALR must clear it.
            seq = li(JALR_REG, target | (1 if rng.random() < 0.3 else 0))
            prog += seq
            prog.append(jalr(rd if rd != JALR_REG else 0, JALR_REG, 0))
        else:
            prog += g

    prog.append(ECALL)
    return prog
