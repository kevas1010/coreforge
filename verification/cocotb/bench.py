"""Clock, reset and memory-port plumbing shared by the cocotb testbenches."""

from __future__ import annotations

from cocotb.triggers import ReadWrite, Timer


class MemoryPort:
    """One ready/valid memory port of the DUT, found by signal name prefix."""

    def __init__(self, dut, prefix: str, writable: bool):
        def signal(name):
            return getattr(dut, f"{prefix}_{name}")
        self.valid = signal("req_valid")
        self.fields = [signal("req_addr"), signal("req_len")]
        self.writable = writable
        if writable:
            self.fields += [signal("req_we"), signal("req_be")]
            self.wdata = signal("req_wdata")
        self.outputs = signal("req_ready"), signal("resp_valid"), signal("resp_rdata")
        self.driven = None

    def request(self):
        if not self.valid.value.integer:
            return None
        req = tuple(f.value.integer for f in self.fields)
        return req if self.writable else req + (0, 0)

    def answer(self, answer):
        if answer == self.driven:
            return
        self.driven = answer
        ready, rdata = answer
        for signal, value in zip(self.outputs, (int(ready), int(rdata is not None), rdata or 0)):
            signal.setimmediatevalue(value)


class Bench:
    """Clock and memory model. Driving the clock from here with immediate
    writes takes a third of the scheduler work of cocotb's Clock plus edge
    triggers, which matters when a program waits millions of cycles for DRAM."""

    def __init__(self, dut, model=None, i_port: MemoryPort | None = None, d_port: MemoryPort | None = None):
        self.dut = dut
        self.model = model
        self.ports = (i_port, d_port)
        self.half = Timer(5, units="ns")

    def _drive_memory(self):
        """Called on the falling edge. Requests depend only on registers, so
        they do not change with what is driven here."""
        i_port, d_port = self.ports
        d_req = d_port.request() if d_port else None
        writing = d_req and d_req[2] or self.model.active[1] and self.model.active[1].we
        answers = self.model.step(i_port.request() if i_port else None, d_req,
                                  d_port.wdata.value.integer if writing else 0)
        for port, answer in zip(self.ports, answers):
            if port:
                port.answer(answer)

    async def reset(self):
        dut = self.dut
        dut.clk.setimmediatevalue(0)
        dut.rst.setimmediatevalue(1)
        await self.half
        for _ in range(3):
            dut.clk.setimmediatevalue(1)
            await self.half
            dut.clk.setimmediatevalue(0)
            await self.half
        dut.rst.setimmediatevalue(0)
        await ReadWrite()       # the first fetch request appears with rst low
        if self.model:
            self._drive_memory()
        await self.half

    async def cycle(self):
        """One rising edge, then stop just before the next one, with all
        combinational logic settled. That is where tests sample."""
        self.dut.clk.setimmediatevalue(1)
        await self.half
        self.dut.clk.setimmediatevalue(0)
        if self.model:
            self._drive_memory()
        await self.half


class CacheBench(Bench):
    """Drives the core side of a cache on its own."""

    def __init__(self, dut, model, **ports):
        super().__init__(dut, model, **ports)
        self.settle = Timer(1, units="ns")

    async def access(self, **request) -> int:
        """Present req_<name>=value until answered, then drop the request.
        Returns the read data."""
        self.dut.clk.setimmediatevalue(1)
        await self.settle       # like a register output, just after the edge
        for name, value in request.items():
            getattr(self.dut, f"req_{name}").setimmediatevalue(value)
        self.dut.req_valid.setimmediatevalue(1)
        await self.half
        self.dut.clk.setimmediatevalue(0)
        self._drive_memory()
        await self.half
        for _ in range(200):
            if self.dut.resp_valid.value.integer:
                assert self.dut.req_ready.value.integer, "response without accepting the request"
                return self.dut.resp_rdata.value.integer
            await self.cycle()
        raise AssertionError(f"no answer to {request}")

    async def idle(self, cycles: int):
        self.dut.clk.setimmediatevalue(1)
        await self.settle
        self.dut.req_valid.setimmediatevalue(0)
        await self.half
        self.dut.clk.setimmediatevalue(0)
        self._drive_memory()
        await self.half
        for _ in range(cycles - 1):
            await self.cycle()


def address_stream(rng, count: int, cache_bytes: int):
    """Word addresses in short runs of one kind: in order, random over four
    cache sizes, or bouncing between two lines that share an index."""
    span = 4 * cache_bytes
    addrs = []
    while len(addrs) < count:
        start = rng.randrange(0, span, 4)
        kind = rng.choice(("sequential", "random", "conflict"))
        for k in range(rng.randint(4, 40)):
            if kind == "sequential":
                addrs.append((start + 4 * k) % span)
            elif kind == "random":
                addrs.append(rng.randrange(0, span, 4))
            else:
                addrs.append((start + k % 2 * cache_bytes) % span)
    return addrs[:count]
