"""Unit-level cocotb test for cf_alu: corner cases plus random vectors,
checked against a Python model of each operation."""

import random

import cocotb
from cocotb.triggers import Timer

M = 0xFFFF_FFFF
OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]  # enum order


def s(v):
    return v - (1 << 32) if v >> 31 else v


def model(op, a, b):
    sh = b & 31
    return {
        "add": (a + b) & M, "sub": (a - b) & M, "sll": (a << sh) & M,
        "slt": int(s(a) < s(b)), "sltu": int(a < b), "xor": a ^ b,
        "srl": a >> sh, "sra": (s(a) >> sh) & M, "or": a | b, "and": a & b,
    }[op]


CORNERS = [0, 1, 2, 31, 32, 0x7FFF_FFFF, 0x8000_0000, 0x8000_0001, 0xFFFF_FFFF, 0xFFFF_FFFE,
           0x5555_5555, 0xAAAA_AAAA]


@cocotb.test()
async def alu_corners_and_random(dut):
    rng = random.Random(int(cocotb.RANDOM_SEED))
    vectors = [(op, a, b) for op in OPS for a in CORNERS for b in CORNERS]
    vectors += [(rng.choice(OPS), rng.getrandbits(32), rng.getrandbits(32)) for _ in range(20000)]
    for op, a, b in vectors:
        dut.op.value = OPS.index(op)
        dut.a.value = a
        dut.b.value = b
        await Timer(1, "ns")
        got = int(dut.y.value)
        want = model(op, a, b)
        assert got == want, f"{op} a=0x{a:08x} b=0x{b:08x}: RTL=0x{got:08x} model=0x{want:08x}"
    dut._log.info("checked %d ALU vectors", len(vectors))
