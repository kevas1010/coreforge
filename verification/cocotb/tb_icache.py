"""cocotb unit test for cf_icache: random and patterned fetches, checked against
the memory contents and a reference cache for every single access."""

import os
import random

import cocotb
from bench import CacheBench, MemoryPort, address_stream
from cache_ref import CacheRef
from dram_model import RandomMemory

SIZE, LINE = int(os.environ["CF_CACHE_BYTES"]), int(os.environ["CF_LINE_BYTES"])


@cocotb.test()
async def hits_misses_and_data(dut):
    # Twice, with different memory contents: the second reset has to clear the
    # valid bits, or the first run's lines would still hit.
    for seed in range(2):
        rng = random.Random(seed)
        image = rng.randbytes(4 * SIZE)
        dut.req_valid.setimmediatevalue(0)
        bench = CacheBench(dut, RandomMemory(image, seed), i_port=MemoryPort(dut, "mem", writable=False))
        await bench.reset()
        ref = CacheRef(SIZE, LINE)
        for n, addr in enumerate(address_stream(rng, 5000, SIZE)):
            if rng.random() < 0.1:
                await bench.idle(rng.randint(1, 5))
            data = await bench.access(addr=addr)
            where = f"run {seed} access {n} addr=0x{addr:x}"
            assert data == int.from_bytes(image[addr:addr + 4], "little"), f"{where}: wrong data 0x{data:08x}"
            hit, _ = ref.access(addr)
            assert (dut.ev_hit.value.integer, dut.ev_miss.value.integer) == (hit, not hit), \
                f"{where}: expected a {'hit' if hit else 'miss'}"
        await bench.idle(1)
