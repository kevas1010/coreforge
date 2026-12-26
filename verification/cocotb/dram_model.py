"""Python memory models behind the pipeline's ready/valid ports.

The testbench calls step() once per clock cycle with the pending requests and
drives the answers back into the RTL. Nothing here depends on the simulator, so
test_dram_model.py can check the timing on its own.

A request is (addr, len, we, be), with len = words - 1. An answer is
(ready, rdata), with rdata None when there is no response this cycle. A read
gets one response per word, on consecutive cycles. A burst write brings word k
in the k-th cycle after acceptance and gets one response at the end.
"""

from __future__ import annotations

import random
from dataclasses import dataclass

I, D = 0, 1
NAMES = ("instruction", "data")


@dataclass
class Transfer:
    addr: int
    len: int
    we: int
    latency: int    # acceptance to first word read, or last word written to response
    t: int = 0      # cycles since acceptance


class MemoryModel:
    """Storage, handshake bookkeeping and protocol checks. Subclasses decide
    when a request is accepted and how long it takes."""

    def __init__(self, image: bytes):
        self.mem = bytearray(image)
        self.held = [None, None]        # presented but not accepted yet
        self.active = [None, None]      # accepted, not finished
        self.accepted_words = []        # single-word data requests: (addr, we, be, wdata)
        self.accepted_fetches = 0
        self.stats = {}                 # extra counts for stats.json

    def latency(self, port: int, reqs, idle: bool) -> int | None:
        """Cycles until the response, or None to keep ready low."""
        raise NotImplementedError

    def step(self, i_req, d_req, wdata: int = 0):
        reqs = (i_req, d_req)
        idle = self.active == [None, None]
        answers = []
        for port, req in enumerate(reqs):
            assert not (self.active[port] and req), \
                f"{NAMES[port]} port: new request while one is outstanding"
            shown = req and (req, wdata if req[2] else None)
            assert self.held[port] in (None, shown), \
                f"{NAMES[port]} port: request changed before it was accepted"
            self.held[port] = None

            ready = False
            if req:
                cycles = self.latency(port, reqs, idle)
                if cycles is None:
                    self.held[port] = shown
                else:
                    ready = True
                    addr, length, we, be = req
                    self.active[port] = Transfer(addr, length, we, cycles)
                    if port == I:
                        self.accepted_fetches += 1
                    elif length == 0:
                        self.accepted_words.append((addr, we, be, wdata))
            rdata = self._advance(port, req[3] if req else 0xF, wdata) if self.active[port] else None
            answers.append((ready, rdata))
        return answers

    def _advance(self, port: int, be: int, wdata: int) -> int | None:
        x = self.active[port]
        rdata = None
        word = x.t if x.we else x.t - x.latency
        base = (x.addr & ~3) + 4 * word
        if x.we:
            if word <= x.len:
                for lane in range(4):
                    if be >> lane & 1:
                        self.mem[base + lane] = wdata >> (8 * lane) & 0xFF
        elif word >= 0:
            rdata = int.from_bytes(self.mem[base:base + 4], "little")
        if x.t == x.latency + x.len:
            self.active[port] = None
            rdata = rdata or 0
        x.t += 1
        return rdata


class RandomMemory(MemoryModel):
    """Independent ports, 0 to 8 cycles per request, ready low at random. For
    shaking out the stall logic, not for measuring.

    If every fetch is slow, instructions reach EX, MEM and WB far apart and
    never depend on each other during a wait. So the seed also picks a profile:
    both ports slow, instant fetch with slow data, or both ports mostly instant.
    """

    # chance of taking the slow path, (instruction, data)
    PROFILES = ((1.0, 1.0), (0.0, 1.0), (0.2, 0.2))

    def __init__(self, image: bytes, seed: int):
        super().__init__(image)
        self.rng = random.Random(seed)
        self.slow = self.PROFILES[seed % len(self.PROFILES)]

    def latency(self, port, reqs, idle):
        if self.rng.random() >= self.slow[port]:
            return 0
        if self.rng.random() < 0.3:
            return None
        return self.rng.randint(0, 8)


class FixedDram(MemoryModel):
    """One request at a time for both ports, `cycles` each, data first."""

    def __init__(self, image: bytes, cycles: int):
        super().__init__(image)
        self.cycles = cycles

    def latency(self, port, reqs, idle):
        if not idle or (port == I and reqs[D]):
            return None
        return self.cycles


class RowDram(FixedDram):
    """Open-page DRAM: each bank keeps the last row it used open.

    The timing is in core cycles and the defaults are placeholders, not taken
    from a datasheet. No refresh, and banks do not overlap.
    Address map: column [9:0], bank [11:10], row above that.
    """

    def __init__(self, image: bytes, row_bytes=1024, banks=4, t_cas=10, t_rcd=10, t_rp=10, controller=5):
        super().__init__(image, cycles=0)
        self.row_bytes, self.banks = row_bytes, banks
        self.costs = {"row_hits": controller + t_cas,
                      "row_empty": controller + t_rcd + t_cas,
                      "row_conflicts": controller + t_rp + t_rcd + t_cas}
        self.open_rows = {}
        self.stats = dict.fromkeys(self.costs, 0)

    def latency(self, port, reqs, idle):
        if super().latency(port, reqs, idle) is None:
            return None
        row, bank = divmod(reqs[port][0] // self.row_bytes, self.banks)
        if bank not in self.open_rows:
            kind = "row_empty"
        else:
            kind = "row_hits" if self.open_rows[bank] == row else "row_conflicts"
        self.open_rows[bank] = row
        self.stats[kind] += 1
        return self.costs[kind]
