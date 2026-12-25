"""Python memory models behind the pipeline's ready/valid ports.

tb_core.py calls step() once per clock cycle with the two pending requests and
drives the answer back into the RTL. Nothing here depends on the simulator, so
test_dram_model.py can check the timing on its own.

A request is an address for the instruction port, or (addr, we, be, wdata) for
the data port. An answer is (ready, rdata), with rdata None when there is no
response this cycle.
"""

from __future__ import annotations

import random

I, D = 0, 1
NAMES = ("instruction", "data")


class MemoryModel:
    """Storage, handshake bookkeeping and protocol checks. Subclasses decide
    when a request is accepted and how long it takes."""

    def __init__(self, image: bytes):
        self.mem = bytearray(image)
        self.held = [None, None]        # presented but not accepted yet
        self.left = [0, 0]              # cycles to the response, 0 = none due
        self.data = [0, 0]
        self.accepted_data = []         # data requests, for the testbench to match
        self.accepted_fetches = 0

    def latency(self, port: int, reqs, idle: bool) -> int | None:
        """Cycles until the response, or None to keep ready low."""
        raise NotImplementedError

    def step(self, i_req, d_req):
        reqs = (i_req, d_req)
        idle = self.left == [0, 0]
        answers = []
        for port, req in enumerate(reqs):
            assert not (self.left[port] and req is not None), \
                f"{NAMES[port]} port: new request while one is outstanding"
            assert self.held[port] in (None, req), \
                f"{NAMES[port]} port: request changed before it was accepted"
            self.held[port] = None

            ready, rdata = False, None
            if self.left[port]:
                self.left[port] -= 1
                if self.left[port] == 0:
                    rdata = self.data[port]
            elif req is not None:
                cycles = self.latency(port, reqs, idle)
                if cycles is None:
                    self.held[port] = req
                else:
                    ready = True
                    self.data[port] = self._access(port, req)
                    if cycles == 0:
                        rdata = self.data[port]
                    self.left[port] = cycles
            answers.append((ready, rdata))
        return answers

    def _access(self, port: int, req) -> int:
        addr, we, be, wdata = (req, 0, 0, 0) if port == I else req
        base = addr & ~3
        if port == D:
            self.accepted_data.append(req)
        else:
            self.accepted_fetches += 1
        if we:
            for lane in range(4):
                if be >> lane & 1:
                    self.mem[base + lane] = wdata >> (8 * lane) & 0xFF
        return int.from_bytes(self.mem[base:base + 4], "little")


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
        if not idle or (port == I and reqs[D] is not None):
            return None
        return self.cycles
