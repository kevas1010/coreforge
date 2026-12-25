# Pipeline hazards. On the single-cycle core these are ordinary instruction
# sequences; on the pipelined core each block targets one hazard path.
# Instructions in the shadow of a taken branch or jump write to the console,
# so if a flush fails the testbench sees console text the reference model
# never printed.
#include "test_macros.h"
TEST_START
    la   s0, buf
    li   s1, 0x10000000          # console
    li   s2, 'X'

    # --- EX/MEM -> EX forwarding (distance 1), both operands ---
    li   t0, 5
    addi t1, t0, 1               # t1 = 6, needs t0 from 1 back
    add  t2, t1, t1              # 12, both operands forwarded
    CHECK(t2, 12)

    # --- MEM/WB -> EX forwarding (distance 2) ---
    li   t0, 7
    nop
    addi t1, t0, 3
    CHECK(t1, 10)

    # --- WB -> ID bypass (distance 3) ---
    li   t0, 9
    nop
    nop
    addi t1, t0, 1
    CHECK(t1, 10)

    # --- forwarding priority: the youngest producer wins ---
    li   t0, 1
    li   t0, 2
    li   t0, 3
    addi t1, t0, 0
    CHECK(t1, 3)

    # --- x0 is never forwarded ---
    addi zero, zero, 77
    add  t1, zero, zero
    CHECK(t1, 0)

    # --- load-use on rs1 ---
    li   t0, 0x1234
    sw   t0, 0(s0)
    lw   t1, 0(s0)
    addi t2, t1, 1               # stall one cycle
    CHECK(t2, 0x1235)

    # --- load-use on rs2 ---
    lw   t1, 0(s0)
    add  t2, zero, t1
    CHECK(t2, 0x1234)

    # --- load then store of the loaded value (rs2 of a store) ---
    lw   t1, 0(s0)
    sw   t1, 4(s0)
    lw   t2, 4(s0)
    CHECK(t2, 0x1234)

    # --- load used as the address of the next load ---
    sw   s0, 8(s0)               # buf[2] = &buf
    lw   t1, 8(s0)
    lw   t2, 0(t1)
    CHECK(t2, 0x1234)

    # --- load followed by an unrelated instruction, then a use (no stall needed) ---
    lw   t1, 0(s0)
    addi t3, zero, 1
    addi t2, t1, 0
    CHECK(t2, 0x1234)

    # --- branch on a just-computed value (forwarded into the comparator) ---
    li   t0, 3
    addi t0, t0, -3
    beqz t0, 1f
    sb   s2, 0(s1)               # shadow: must not execute
    j    fail
1:
    # --- branch on a just-loaded value (load-use stall before a branch) ---
    li   t0, 42
    sw   t0, 12(s0)
    lw   t1, 12(s0)
    bne  t1, t0, fail

    # --- taken branch shadow: two instructions must be squashed ---
    li   t4, 0
    j    2f
    addi t4, t4, 1               # shadow 1
    sb   s2, 0(s1)               # shadow 2
2:  CHECK(t4, 0)

    # --- JAL link register used immediately ---
    jal  t0, 3f
3:  la   t1, 3b

    addi gp, gp, 1
    bne  t0, t1, fail

    # --- JALR target from a just-computed register ---
    la   t0, 4f
    addi t0, t0, 0
    jalr t1, 0(t0)
    sb   s2, 0(s1)               # shadow
    j    fail
4:
    # --- JALR target from a just-loaded register ---
    la   t0, 5f
    sw   t0, 16(s0)
    lw   t1, 16(s0)
    jalr zero, 0(t1)
    sb   s2, 0(s1)               # shadow
    j    fail
5:
    # --- back-to-back taken branches ---
    li   t0, 0
    beqz t0, 6f
    j    fail
6:  beqz t0, 7f
    j    fail
7:
    # --- store then load the same address back-to-back ---
    li   t0, 0x55aa
    sh   t0, 20(s0)
    lhu  t1, 20(s0)
    CHECK(t1, 0x55aa)

    # --- long dependency chain ---
    li   t0, 1
    add  t0, t0, t0
    add  t0, t0, t0
    add  t0, t0, t0
    add  t0, t0, t0
    add  t0, t0, t0
    CHECK(t0, 32)

    # --- a loop with a load-use and a backward branch ---
    li   t0, 0
    li   t1, 0
    li   t2, 4
    sw   t2, 24(s0)
8:  lw   t3, 24(s0)
    add  t1, t1, t3
    addi t0, t0, 1
    blt  t0, t2, 8b
    CHECK(t1, 16)
TEST_END
    # ECALL shadow: nothing after ECALL may execute, on either core.
    sb   s2, 0(s1)

    .data
    .align 4
buf: .space 32
