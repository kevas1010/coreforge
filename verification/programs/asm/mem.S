# Loads and stores of every width and byte offset, sign/zero extension, and
# store byte-lane masking.
#include "test_macros.h"
TEST_START
    la   s0, buf

    li   t0, 0x80ff7f01
    sw   t0, 0(s0)
    lw   a1, 0(s0);   CHECK(a1, 0x80ff7f01)
    lb   a1, 0(s0);   CHECK(a1, 0x01)
    lb   a1, 1(s0);   CHECK(a1, 0x7f)
    lb   a1, 2(s0);   CHECK(a1, -1)
    lb   a1, 3(s0);   CHECK(a1, 0xffffff80)
    lbu  a1, 2(s0);   CHECK(a1, 0xff)
    lbu  a1, 3(s0);   CHECK(a1, 0x80)
    lh   a1, 0(s0);   CHECK(a1, 0x7f01)
    lh   a1, 2(s0);   CHECK(a1, 0xffff80ff)
    lhu  a1, 2(s0);   CHECK(a1, 0x80ff)

    # Byte stores touch exactly one lane.
    li   t0, 0x11223344
    sw   t0, 4(s0)
    li   t1, 0xaa
    sb   t1, 5(s0)
    lw   a1, 4(s0);   CHECK(a1, 0x1122aa44)
    sb   t1, 7(s0)
    lw   a1, 4(s0);   CHECK(a1, 0xaa22aa44)

    # Half stores touch exactly two lanes; upper bits of rs2 are ignored.
    li   t1, 0x9876beef
    sh   t1, 6(s0)
    lw   a1, 4(s0);   CHECK(a1, 0xbeefaa44)
    sh   t1, 4(s0)
    lw   a1, 4(s0);   CHECK(a1, 0xbeefbeef)

    # Negative offsets.
    addi s1, s0, 8
    li   t0, 0x01020304
    sw   t0, -8(s1)
    lw   a1, 0(s0);   CHECK(a1, 0x01020304)
    lbu  a1, -5(s1);  CHECK(a1, 0x01)

    # Load into x0 is discarded.
    lw   zero, 0(s0)
    CHECK(zero, 0)

    # Store then load the same word back-to-back.
    li   t0, 0xcafef00d
    sw   t0, 12(s0)
    lw   a1, 12(s0);  CHECK(a1, 0xcafef00d)
TEST_END

    .data
    .align 4
buf: .space 32
