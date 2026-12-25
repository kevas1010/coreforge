"""Timing and protocol checks for dram_model.py, without a simulator."""

import pytest
from dram_model import FixedDram

IMAGE = bytes(range(64))
LOAD8 = (8, 0, 0, 0)


def run(mem, i_req=None, d_req=None, cycles=20):
    """Present requests until accepted. Returns {port: (accept, response, rdata)}."""
    reqs, accept, done = [i_req, d_req], {}, {}
    for t in range(cycles):
        for port, (ready, rdata) in enumerate(mem.step(*reqs)):
            if ready:
                accept[port], reqs[port] = t, None
            if rdata is not None:
                done[port] = (accept[port], t, rdata)
    return done


@pytest.mark.parametrize("latency", [1, 5])
def test_response_after_latency(latency):
    assert run(FixedDram(IMAGE, latency), i_req=4) == {0: (0, latency, 0x07060504)}


def test_data_goes_first():
    done = run(FixedDram(IMAGE, 5), i_req=4, d_req=LOAD8)
    assert done[1] == (0, 5, 0x0B0A0908)
    assert done[0][:2] == (6, 11)


def test_store_writes_only_enabled_bytes():
    mem = FixedDram(IMAGE, 3)
    run(mem, d_req=(8, 1, 0b0110, 0xAABBCCDD))
    assert mem.mem[8:12] == bytes([8, 0xCC, 0xBB, 11])
    assert mem.mem[:8] + mem.mem[12:] == IMAGE[:8] + IMAGE[12:]


def test_second_request_is_an_error():
    mem = FixedDram(IMAGE, 5)
    mem.step(0, None)
    with pytest.raises(AssertionError, match="outstanding"):
        mem.step(4, None)


@pytest.mark.parametrize("second", [8, None])
def test_changing_a_waiting_request_is_an_error(second):
    mem = FixedDram(IMAGE, 5)
    mem.step(0, LOAD8)              # data wins, so the fetch has to wait
    with pytest.raises(AssertionError, match="changed"):
        mem.step(second, None)
