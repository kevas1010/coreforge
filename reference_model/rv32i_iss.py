"""CoreForge RV32I instruction set simulator (reference model).

Written from the RISC-V Unprivileged ISA manual, chapter 2 (RV32I), without
looking at the CoreForge RTL. Its job is to say what the architectural state
must be after every instruction so the testbench can compare the RTL against it.

The model is deliberately written in a different style from the RTL: it
decodes by mnemonic, keeps memory as a bytearray, and uses Python integers
with explicit masking. Sharing code or structure with the RTL would let the
same misunderstanding of the spec slip into both and pass every test.

Platform rules (these must match docs/ARCHITECTURE.md, not the RTL source):
  * RAM: 64 KiB at address 0, little-endian, code and data share it.
  * CONSOLE: a store to 0x1000_0000 emits its low byte; loads there return 0.
  * ECALL / EBREAK retire and then halt.
  * Illegal instructions and misaligned accesses or jump targets do not
    retire. They raise Trap with the RISC-V mcause value.
"""

from __future__ import annotations

from dataclasses import dataclass, field

MASK32 = 0xFFFF_FFFF

CAUSE_INSN_MISALIGNED = 0
CAUSE_ILLEGAL_INSN = 2
CAUSE_LOAD_MISALIGNED = 4
CAUSE_STORE_MISALIGNED = 6

CONSOLE_ADDR = 0x1000_0000


class Trap(Exception):
    def __init__(self, cause: int, pc: int, insn: int):
        super().__init__(f"trap cause={cause} pc=0x{pc:08x} insn=0x{insn:08x}")
        self.cause = cause
        self.pc = pc
        self.insn = insn


class BusError(Exception):
    """Access outside RAM and outside the console register."""


class Halted(Exception):
    pass


def sext(value: int, bits: int) -> int:
    """Sign-extend `bits`-wide value to a Python int."""
    sign = 1 << (bits - 1)
    value &= (1 << bits) - 1
    return (value ^ sign) - sign


def to_signed(v: int) -> int:
    return sext(v, 32)


@dataclass
class Retire:
    """Everything one retired instruction did. Mirrors the RTL ret_* trace."""
    pc: int
    insn: int
    mnemonic: str
    next_pc: int
    rd: int = 0          # 0 means no register write
    rd_wdata: int = 0
    mem_addr: int = 0
    mem_rmask: int = 0
    mem_wmask: int = 0
    mem_wdata: int = 0   # lane-replicated, same as the bus value
    branch_taken: bool | None = None


@dataclass
class RV32ISS:
    mem_bytes: int = 65536
    reset_pc: int = 0
    regs: list[int] = field(default_factory=lambda: [0] * 32)
    pc: int = 0
    halted: bool = False
    console: bytearray = field(default_factory=bytearray)
    instret: int = 0

    def __post_init__(self) -> None:
        self.mem = bytearray(self.mem_bytes)
        self.pc = self.reset_pc

    # ------------------------------------------------------------------ loading
    def load_words(self, words: list[int], base: int = 0) -> None:
        for i, w in enumerate(words):
            self.mem[base + 4 * i: base + 4 * i + 4] = (w & MASK32).to_bytes(4, "little")

    def load_hex(self, path: str) -> None:
        """Load the same one-word-per-line file the RTL $readmemh loads."""
        words = []
        with open(path) as f:
            for line in f:
                line = line.split("//")[0].strip()
                if line:
                    words.append(int(line, 16))
        self.load_words(words)

    # ------------------------------------------------------------------ memory
    def _check_ram(self, addr: int, size: int) -> None:
        if addr + size > self.mem_bytes:
            raise BusError(f"access to unmapped address 0x{addr:08x}")

    def read(self, addr: int, size: int) -> int:
        if addr & ~3 == CONSOLE_ADDR:
            return 0
        self._check_ram(addr, size)
        return int.from_bytes(self.mem[addr:addr + size], "little")

    def write(self, addr: int, size: int, value: int) -> None:
        if addr & ~3 == CONSOLE_ADDR:
            if addr & 3 == 0:     # only the low byte lane drives the console
                self.console.append(value & 0xFF)
            return
        self._check_ram(addr, size)
        self.mem[addr:addr + size] = (value & ((1 << (8 * size)) - 1)).to_bytes(size, "little")

    def fetch(self, addr: int) -> int:
        self._check_ram(addr, 4)
        return int.from_bytes(self.mem[addr:addr + 4], "little")

    # ------------------------------------------------------------------ regs
    def x(self, i: int) -> int:
        return 0 if i == 0 else self.regs[i]

    # ------------------------------------------------------------------ step
    def step(self) -> Retire:
        """Execute one instruction. Returns its Retire record.

        Raises Trap (state unchanged) or Halted (already halted).
        """
        if self.halted:
            raise Halted()

        pc = self.pc
        insn = self.fetch(pc)

        opcode = insn & 0x7F
        rd = (insn >> 7) & 0x1F
        f3 = (insn >> 12) & 0x7
        rs1 = (insn >> 15) & 0x1F
        rs2 = (insn >> 20) & 0x1F
        f7 = insn >> 25

        imm_i = sext(insn >> 20, 12)
        imm_s = sext(((insn >> 25) << 5) | ((insn >> 7) & 0x1F), 12)
        imm_b = sext((((insn >> 31) & 1) << 12) | (((insn >> 7) & 1) << 11)
                     | (((insn >> 25) & 0x3F) << 5) | (((insn >> 8) & 0xF) << 1), 13)
        imm_u = insn & 0xFFFF_F000
        imm_j = sext((((insn >> 31) & 1) << 20) | (((insn >> 12) & 0xFF) << 12)
                     | (((insn >> 20) & 1) << 11) | (((insn >> 21) & 0x3FF) << 1), 21)

        a = self.x(rs1)
        b = self.x(rs2)

        def illegal() -> Trap:
            return Trap(CAUSE_ILLEGAL_INSN, pc, insn)

        r = Retire(pc=pc, insn=insn, mnemonic="?", next_pc=(pc + 4) & MASK32)
        wb: int | None = None

        if opcode == 0b0110111:
            r.mnemonic, wb = "lui", imm_u
        elif opcode == 0b0010111:
            r.mnemonic, wb = "auipc", (pc + imm_u) & MASK32
        elif opcode == 0b1101111:
            r.mnemonic = "jal"
            r.next_pc = (pc + imm_j) & MASK32
            wb = (pc + 4) & MASK32
        elif opcode == 0b1100111:
            if f3 != 0:
                raise illegal()
            r.mnemonic = "jalr"
            r.next_pc = (a + imm_i) & MASK32 & ~1
            wb = (pc + 4) & MASK32
        elif opcode == 0b1100011:
            names = {0: "beq", 1: "bne", 4: "blt", 5: "bge", 6: "bltu", 7: "bgeu"}
            if f3 not in names:
                raise illegal()
            r.mnemonic = names[f3]
            sa, sb = to_signed(a), to_signed(b)
            taken = {
                "beq": a == b, "bne": a != b,
                "blt": sa < sb, "bge": sa >= sb,
                "bltu": a < b, "bgeu": a >= b,
            }[r.mnemonic]
            r.branch_taken = taken
            if taken:
                r.next_pc = (pc + imm_b) & MASK32
        elif opcode == 0b0000011:
            widths = {0: ("lb", 1, True), 1: ("lh", 2, True), 2: ("lw", 4, False),
                      4: ("lbu", 1, False), 5: ("lhu", 2, False)}
            if f3 not in widths:
                raise illegal()
            r.mnemonic, size, signed = widths[f3]
            addr = (a + imm_i) & MASK32
            if addr % size:
                raise Trap(CAUSE_LOAD_MISALIGNED, pc, insn)
            val = self.read(addr, size)
            wb = sext(val, 8 * size) & MASK32 if signed else val
            r.mem_addr = addr
            r.mem_rmask = ((1 << size) - 1) << (addr & 3)
        elif opcode == 0b0100011:
            widths = {0: ("sb", 1), 1: ("sh", 2), 2: ("sw", 4)}
            if f3 not in widths:
                raise illegal()
            r.mnemonic, size = widths[f3]
            addr = (a + imm_s) & MASK32
            if addr % size:
                raise Trap(CAUSE_STORE_MISALIGNED, pc, insn)
            data = b & ((1 << (8 * size)) - 1)
            self_write = (addr, size, data)
            r.mem_addr = addr
            r.mem_wmask = ((1 << size) - 1) << (addr & 3)
            r.mem_wdata = int.from_bytes(data.to_bytes(size, "little") * (4 // size), "little")
        elif opcode == 0b0010011:
            shamt = (insn >> 20) & 0x1F
            if f3 == 0:
                r.mnemonic, wb = "addi", (a + imm_i) & MASK32
            elif f3 == 2:
                r.mnemonic, wb = "slti", int(to_signed(a) < imm_i)
            elif f3 == 3:
                r.mnemonic, wb = "sltiu", int(a < (imm_i & MASK32))
            elif f3 == 4:
                r.mnemonic, wb = "xori", (a ^ imm_i) & MASK32
            elif f3 == 6:
                r.mnemonic, wb = "ori", (a | imm_i) & MASK32
            elif f3 == 7:
                r.mnemonic, wb = "andi", (a & imm_i) & MASK32
            elif f3 == 1:
                if f7 != 0:
                    raise illegal()
                r.mnemonic, wb = "slli", (a << shamt) & MASK32
            else:  # f3 == 5
                if f7 == 0:
                    r.mnemonic, wb = "srli", a >> shamt
                elif f7 == 0b0100000:
                    r.mnemonic, wb = "srai", (to_signed(a) >> shamt) & MASK32
                else:
                    raise illegal()
        elif opcode == 0b0110011:
            ops = {
                (0, 0): ("add", lambda: a + b),
                (0, 0x20): ("sub", lambda: a - b),
                (1, 0): ("sll", lambda: a << (b & 0x1F)),
                (2, 0): ("slt", lambda: int(to_signed(a) < to_signed(b))),
                (3, 0): ("sltu", lambda: int(a < b)),
                (4, 0): ("xor", lambda: a ^ b),
                (5, 0): ("srl", lambda: a >> (b & 0x1F)),
                (5, 0x20): ("sra", lambda: to_signed(a) >> (b & 0x1F)),
                (6, 0): ("or", lambda: a | b),
                (7, 0): ("and", lambda: a & b),
            }
            if (f3, f7) not in ops:
                raise illegal()
            r.mnemonic, fn = ops[(f3, f7)]
            wb = fn() & MASK32
        elif opcode == 0b0001111:
            if f3 != 0:
                raise illegal()
            r.mnemonic = "fence"
        elif opcode == 0b1110011:
            if insn == 0x0000_0073:
                r.mnemonic = "ecall"
            elif insn == 0x0010_0073:
                r.mnemonic = "ebreak"
            else:
                raise illegal()
        else:
            raise illegal()

        # A jump or taken branch to a non-word-aligned target traps on the
        # jump itself (no C extension, so IALIGN = 32).
        if r.next_pc & 3:
            raise Trap(CAUSE_INSN_MISALIGNED, pc, insn)

        # ---- commit: nothing above this line changed state ----
        if opcode == 0b0100011:
            self.write(*self_write)
        if wb is not None and rd != 0:
            self.regs[rd] = wb & MASK32
            r.rd, r.rd_wdata = rd, wb & MASK32
        self.pc = r.next_pc
        self.instret += 1
        if r.mnemonic in ("ecall", "ebreak"):
            self.halted = True
        return r

    def run(self, max_steps: int = 1_000_000) -> list[Retire]:
        trace = []
        for _ in range(max_steps):
            if self.halted:
                break
            trace.append(self.step())
        return trace
