# LUI, AUIPC, writes to x0, and FENCE as a no-op.
#include "test_macros.h"
TEST_START
    lui  a1, 0xfffff;      CHECK(a1, 0xfffff000)
    lui  a1, 0x00001;      CHECK(a1, 0x00001000)
    lui  a1, 0;            CHECK(a1, 0)

    # AUIPC adds to the address of the AUIPC itself.
here:
    auipc a1, 0
    la    t0, here
    addi gp, gp, 1
    bne   a1, t0, fail
here2:
    auipc a1, 1
    la    t0, here2
    li    t1, 0x1000
    add   t0, t0, t1
    addi gp, gp, 1
    bne   a1, t0, fail

    # x0 ignores writes from every instruction class.
    addi zero, zero, 5;    CHECK(zero, 0)
    lui  zero, 0x12345;    CHECK(zero, 0)
    auipc zero, 1;         CHECK(zero, 0)
    add  zero, gp, gp;     CHECK(zero, 0)

    fence
    li   a1, 7;            CHECK(a1, 7)
TEST_END
