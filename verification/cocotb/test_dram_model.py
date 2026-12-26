"""Timing and protocol checks for dram_model.py, without a simulator."""

import pytest
from dram_model import FixedDram, RowDram

IMAGE = bytes(range(64))
FETCH4 = (4, 0, 0, 0)
LOAD8 = (8, 0, 0, 0)


def run(mem, i_req=None, d_req=None, wdata=(0,), cycles=20):
    """Present requests until accepted. wdata is the word per cycle from the
    start. Returns {port: (accept cycle, {response cycle: rdata})}."""
    reqs, accept, done = [i_req, d_req], {}, {0: {}, 1: {}}
    for t in range(cycles):
        for port, (ready, rdata) in enumerate(mem.step(*reqs, wdata[min(t, len(wdata) - 1)])):
            if ready:
                accept[port], reqs[port] = t, None
            if rdata is not None:
                done[port][t] = rdata
    return {port: (accept[port], done[port]) for port in accept}


@pytest.mark.parametrize("latency", [1, 5])
def test_response_after_latency(latency):
    assert run(FixedDram(IMAGE, latency), i_req=FETCH4) == {0: (0, {latency: 0x07060504})}


def test_data_goes_first():
    done = run(FixedDram(IMAGE, 5), i_req=FETCH4, d_req=LOAD8)
    assert done == {1: (0, {5: 0x0B0A0908}), 0: (6, {11: 0x07060504})}


def test_burst_read_sends_one_word_per_cycle():
    _, words = run(FixedDram(IMAGE, 5), i_req=(16, 3, 0, 0))[0]
    assert list(words) == [5, 6, 7, 8]
    assert b"".join(w.to_bytes(4, "little") for w in words.values()) == IMAGE[16:32]


def test_burst_write_answers_once():
    mem = FixedDram(IMAGE, 5)
    assert run(mem, d_req=(16, 3, 1, 0xF), wdata=(1, 2, 3, 4)) == {1: (0, {8: 0})}
    assert mem.mem[16:32] == b"".join(n.to_bytes(4, "little") for n in (1, 2, 3, 4))
    assert mem.mem[:16] + mem.mem[32:] == IMAGE[:16] + IMAGE[32:]


def test_store_writes_only_enabled_bytes():
    mem = FixedDram(IMAGE, 3)
    run(mem, d_req=(8, 0, 1, 0b0110), wdata=(0xAABBCCDD,))
    assert mem.mem[8:12] == bytes([8, 0xCC, 0xBB, 11])
    assert mem.mem[:8] + mem.mem[12:] == IMAGE[:8] + IMAGE[12:]


def test_second_request_is_an_error():
    mem = FixedDram(IMAGE, 5)
    mem.step(FETCH4, None)
    with pytest.raises(AssertionError, match="outstanding"):
        mem.step(FETCH4, None)


@pytest.mark.parametrize("second", [LOAD8, None])
def test_changing_a_waiting_request_is_an_error(second):
    mem = FixedDram(IMAGE, 5)
    mem.step(FETCH4, LOAD8)              # data wins, so the fetch has to wait
    with pytest.raises(AssertionError, match="changed"):
        mem.step(second, None)


@pytest.mark.parametrize("second,kind,cycles", [
    (0x0010, "row_hits", 15),           # same row
    (0x03FC, "row_hits", 15),           # last word of the same row
    (0x0400, "row_empty", 25),          # next bank, nothing open there
    (0x1000, "row_conflicts", 35),      # same bank, next row
])
def test_row_buffer(second, kind, cycles):
    mem = RowDram(bytes(0x2000))
    assert list(run(mem, i_req=(0, 0, 0, 0), cycles=40)[0][1]) == [25]
    before = dict(mem.stats)
    assert list(run(mem, i_req=(second, 0, 0, 0), cycles=40)[0][1]) == [cycles]
    assert mem.stats[kind] == before[kind] + 1 and sum(mem.stats.values()) == 2


def test_other_bank_keeps_its_row_open():
    mem = RowDram(bytes(0x2000))
    for addr in (0x0000, 0x1400, 0x0004):
        run(mem, i_req=(addr, 0, 0, 0), cycles=40)
    assert mem.stats == {"row_hits": 1, "row_empty": 2, "row_conflicts": 0}
