# Every branch condition, both taken and not taken, with signed/unsigned
# boundary values. A wrongly taken branch lands on `fail` directly.
#include "test_macros.h"
TEST_START
    li   s0, -1
    li   s1, 1
    li   s2, 0x80000000
    li   s3, 0x7fffffff

#define TAKEN(op, a, b)        addi gp, gp, 1; op a, b, 1f; j fail; 1:
#define NOT_TAKEN(op, a, b)    addi gp, gp, 1; op a, b, fail

    TAKEN(beq, s1, s1)
    NOT_TAKEN(beq, s0, s1)
    TAKEN(bne, s0, s1)
    NOT_TAKEN(bne, s0, s0)
    TAKEN(blt, s0, s1)          # -1 < 1 signed
    NOT_TAKEN(blt, s1, s0)
    NOT_TAKEN(blt, s1, s1)
    TAKEN(blt, s2, s3)          # INT_MIN < INT_MAX
    TAKEN(bge, s1, s0)
    TAKEN(bge, s1, s1)          # equal counts as >=
    NOT_TAKEN(bge, s0, s1)
    TAKEN(bltu, s1, s0)         # 1 < 0xffffffff unsigned
    NOT_TAKEN(bltu, s0, s1)
    NOT_TAKEN(bltu, s1, s1)
    TAKEN(bltu, s3, s2)
    TAKEN(bgeu, s0, s1)
    TAKEN(bgeu, s1, s1)
    NOT_TAKEN(bgeu, s1, s0)
    TAKEN(beq, zero, zero)

    # Backward branch: a short countdown loop must run exactly 5 times.
    li   t0, 5
    li   t1, 0
2:  addi t1, t1, 1
    addi t0, t0, -1
    bnez t0, 2b
    CHECK(t1, 5)
TEST_END
