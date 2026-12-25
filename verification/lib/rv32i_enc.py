"""Tiny RV32I instruction encoder used by the random test generator.

Each function returns one 32-bit machine word. Field layouts follow the base
instruction formats (R, I, S, B, U, J) in the RISC-V Unprivileged ISA manual,
section 2.2. GCC's assembler handles the directed tests; this encoder lets the
random generator build programs without a toolchain round trip.
"""

MASK32 = 0xFFFF_FFFF


def _chk(v: int, bits: int, signed: bool = True) -> int:
    lo, hi = (-(1 << (bits - 1)), (1 << (bits - 1)) - 1) if signed else (0, (1 << bits) - 1)
    if not lo <= v <= hi:
        raise ValueError(f"immediate {v} does not fit in {bits} bits")
    return v & ((1 << bits) - 1)


def r_type(f7, rs2, rs1, f3, rd, op):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def i_type(imm, rs1, f3, rd, op):
    return (_chk(imm, 12) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def s_type(imm, rs2, rs1, f3, op):
    u = _chk(imm, 12)
    return ((u >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((u & 0x1F) << 7) | op


def b_type(imm, rs2, rs1, f3, op=0b1100011):
    if imm & 1:
        raise ValueError("branch offset must be even")
    u = _chk(imm, 13)
    return (((u >> 12) & 1) << 31) | (((u >> 5) & 0x3F) << 25) | (rs2 << 20) | (rs1 << 15) \
        | (f3 << 12) | (((u >> 1) & 0xF) << 8) | (((u >> 11) & 1) << 7) | op


def u_type(imm20, rd, op):
    return (_chk(imm20, 20, signed=False) << 12) | (rd << 7) | op


def j_type(imm, rd, op=0b1101111):
    if imm & 1:
        raise ValueError("jump offset must be even")
    u = _chk(imm, 21)
    return (((u >> 20) & 1) << 31) | (((u >> 1) & 0x3FF) << 21) | (((u >> 11) & 1) << 20) \
        | (((u >> 12) & 0xFF) << 12) | (rd << 7) | op


OP, OP_IMM, LOAD, STORE = 0b0110011, 0b0010011, 0b0000011, 0b0100011

R_OPS = {  # name: (funct7, funct3)
    "add": (0, 0), "sub": (0x20, 0), "sll": (0, 1), "slt": (0, 2), "sltu": (0, 3),
    "xor": (0, 4), "srl": (0, 5), "sra": (0x20, 5), "or": (0, 6), "and": (0, 7),
}
I_OPS = {"addi": 0, "slti": 2, "sltiu": 3, "xori": 4, "ori": 6, "andi": 7}
SHIFT_I_OPS = {"slli": (0, 1), "srli": (0, 5), "srai": (0x20, 5)}
LOADS = {"lb": 0, "lh": 1, "lw": 2, "lbu": 4, "lhu": 5}
STORES = {"sb": 0, "sh": 1, "sw": 2}
BRANCHES = {"beq": 0, "bne": 1, "blt": 4, "bge": 5, "bltu": 6, "bgeu": 7}


def alu_r(name, rd, rs1, rs2):
    f7, f3 = R_OPS[name]
    return r_type(f7, rs2, rs1, f3, rd, OP)


def alu_i(name, rd, rs1, imm):
    return i_type(imm, rs1, I_OPS[name], rd, OP_IMM)


def shift_i(name, rd, rs1, shamt):
    f7, f3 = SHIFT_I_OPS[name]
    return r_type(f7, shamt & 0x1F, rs1, f3, rd, OP_IMM)


def load(name, rd, rs1, imm):
    return i_type(imm, rs1, LOADS[name], rd, LOAD)


def store(name, rs2, rs1, imm):
    return s_type(imm, rs2, rs1, STORES[name], STORE)


def branch(name, rs1, rs2, offset):
    return b_type(offset, rs2, rs1, BRANCHES[name])


def lui(rd, imm20):
    return u_type(imm20, rd, 0b0110111)


def auipc(rd, imm20):
    return u_type(imm20, rd, 0b0010111)


def jal(rd, offset):
    return j_type(offset, rd)


def jalr(rd, rs1, imm):
    return i_type(imm, rs1, 0, rd, 0b1100111)


ECALL = 0x0000_0073
EBREAK = 0x0010_0073
FENCE = 0x0FF0_000F
NOP = 0x0000_0013


def li(rd, value):
    """Load a 32-bit constant: LUI + ADDI, with the usual +0x800 rounding."""
    value &= MASK32
    lo = value & 0xFFF
    if lo >= 0x800:
        lo -= 0x1000
    hi = ((value - lo) >> 12) & 0xFFFFF
    return [lui(rd, hi), alu_i("addi", rd, rd, lo)]
