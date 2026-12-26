"""cocotb unit test for cf_dcache: random and patterned loads and stores of
every width, checked against a plain byte array and a reference cache."""

import os
import random

import cocotb
from bench import CacheBench, MemoryPort, address_stream
from cache_ref import CacheRef
from dram_model import RandomMemory

SIZE, LINE = int(os.environ["CF_CACHE_BYTES"]), int(os.environ["CF_LINE_BYTES"])
WRITE_BACK = os.environ["CF_WRITE_BACK"] == "1"
MASKS = (0b0001, 0b0010, 0b0100, 0b1000, 0b0011, 0b1100, 0b1111)


@cocotb.test()
async def hits_misses_and_data(dut):
    for seed in range(2):
        rng = random.Random(seed)
        shadow = bytearray(rng.randbytes(4 * SIZE))
        model = RandomMemory(shadow, seed)
        dut.req_valid.setimmediatevalue(0)
        bench = CacheBench(dut, model, d_port=MemoryPort(dut, "mem", writable=True))
        await bench.reset()
        ref = CacheRef(SIZE, LINE, WRITE_BACK)
        writebacks = 0
        for n, addr in enumerate(address_stream(rng, 5000, SIZE)):
            if rng.random() < 0.1:
                await bench.idle(rng.randint(1, 5))
            write = rng.random() < 0.4
            be = rng.choice(MASKS) if write else 0
            wdata = rng.getrandbits(32)
            data = await bench.access(addr=addr, we=int(write), be=be, wdata=wdata)
            where = f"run {seed} access {n} {'store' if write else 'load'} addr=0x{addr:x}"

            if write:
                for lane in range(4):
                    if be >> lane & 1:
                        shadow[addr + lane] = wdata >> (8 * lane) & 0xFF
            else:
                want = int.from_bytes(shadow[addr:addr + 4], "little")
                assert data == want, f"{where}: got 0x{data:08x}, expected 0x{want:08x}"

            hit, evicted = ref.access(addr, write)
            writebacks += evicted
            got = [getattr(dut, f"ev_{e}").value.integer for e in ("load_hit", "load_miss", "store_hit", "store_miss")]
            want = [not write and hit, not write and not hit, write and hit, write and not hit]
            assert got == want, f"{where}: expected a {'hit' if hit else 'miss'}, events {got}"

            if not WRITE_BACK:
                word = shadow[addr:addr + 4]
                assert not write or model.mem[addr:addr + 4] == word, f"{where}: not written through"
        await bench.idle(1)

        # Loads that miss everywhere push out what is still dirty.
        for addr in list(range(0, SIZE, LINE)) + list(range(SIZE, 2 * SIZE, LINE)):
            await bench.access(addr=addr, we=0, be=0, wdata=0)
        await bench.idle(1)
        assert model.mem == shadow, f"run {seed}: final memory differs"
        assert WRITE_BACK == (writebacks > 0)
