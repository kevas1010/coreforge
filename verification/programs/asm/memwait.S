# Hazards that only matter while a load or store holds the pipeline in MEM.
# With zero-latency memory these are ordinary sequences; test_latency and
# test_dram run them with memory that makes the core wait.
#include "test_macros.h"
TEST_START
    la   s0, buf
    li   s1, 0x10000000          # console
    li   s2, 'X'
    li   t3, 40
    sw   t3, 0(s0)

    # --- result in WB, store waiting in MEM, consumer frozen in EX ---
    li   t0, 1
    nop
    nop
    li   t0, 7
    sw   t3, 4(s0)
    addi t1, t0, 1               # t0 as rs1
    CHECK(t1, 8)
    li   t0, 1
    nop
    nop
    li   t0, 9
    sw   t3, 8(s0)
    sub  t1, t3, t0              # t0 as rs2
    CHECK(t1, 31)
    li   t0, 1
    nop
    nop
    li   t0, 11
    lw   t2, 0(s0)
    sw   t0, 12(s0)              # t0 as store data, behind a load
    lw   t1, 12(s0)
    CHECK(t1, 11)

    # --- load-use pair stuck behind a store, then behind a load ---
    sw   t3, 16(s0)
    lw   t0, 0(s0)
    addi t1, t0, 2
    CHECK(t1, 42)
    lw   t2, 4(s0)
    lw   t0, 0(s0)
    add  t1, t0, t2
    CHECK(t1, 80)

    # --- branch and jump resolved in EX while MEM waits ---
    sw   t3, 20(s0)
    beq  zero, zero, 1f
    sb   s2, 0(s1)
    sb   s2, 0(s1)
1:  lw   t0, 0(s0)
    j    2f
    sb   s2, 0(s1)
    sb   s2, 0(s1)
2:  CHECK(t0, 40)

    # --- back-to-back stores and loads, with a console store in between ---
    li   t0, 1
    li   t1, 2
    li   t2, '.'
    sb   t0, 24(s0)
    sb   t1, 25(s0)
    sb   t2, 0(s1)
    sb   t0, 26(s0)
    sb   t1, 27(s0)
    lw   t0, 24(s0)
    CHECK(t0, 0x02010201)

    # --- ECALL behind a store that is still waiting ---
    li   a0, 0
    sw   t3, 28(s0)
    ecall
    sb   s2, 0(s1)
TEST_END

    .data
    .align 4
buf: .space 32
