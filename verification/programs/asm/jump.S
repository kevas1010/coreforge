# JAL / JALR: targets, link values, rd = x0, rs1 == rd, and LSB clearing.
#include "test_macros.h"
TEST_START
    # JAL writes pc+4 into rd and jumps.
    addi gp, gp, 1
    jal  ra, 1f
r1: j    fail
1:  la   t0, r1
    bne  ra, t0, fail

    # JAL with rd = x0 (plain `j`) writes nothing.
    addi gp, gp, 1
    j    2f
    j    fail
2:  CHECK(zero, 0)

    # JALR jumps to rs1 + imm and links.
    addi gp, gp, 1
    la   t1, 3f
    jalr ra, 0(t1)
r3: j    fail
3:  la   t0, r3
    bne  ra, t0, fail

    # JALR clears bit 0 of the target.
    addi gp, gp, 1
    la   t1, 4f
    addi t1, t1, 1
    jalr zero, 0(t1)
    j    fail
4:
    # JALR with negative immediate.
    addi gp, gp, 1
    la   t1, 5f
    addi t1, t1, 16
    jalr zero, -16(t1)
    j    fail
5:
    # rd == rs1: the link must be written AFTER the target is computed.
    addi gp, gp, 1
    la   t2, 6f
    jalr t2, 0(t2)
r6: j    fail
6:  la   t0, r6
    bne  t2, t0, fail

    # Call/return through a subroutine.
    li   a1, 0
    call sub
    CHECK(a1, 42)
TEST_END
sub:
    li   a1, 42
    ret
