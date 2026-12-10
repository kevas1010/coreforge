# Register-register and register-immediate ALU instructions, including the
# signed/unsigned and shift-amount edge cases.
#include "test_macros.h"
TEST_START
    li   s0, 0x7fffffff
    li   s1, 0x80000000
    li   s2, -1
    li   s3, 5

    add  a1, s0, s3;    CHECK(a1, 0x80000004)   # signed overflow wraps
    add  a1, s2, s3;    CHECK(a1, 4)
    sub  a1, s1, s3;    CHECK(a1, 0x7ffffffb)
    sub  a1, zero, s3;  CHECK(a1, -5)
    xor  a1, s0, s2;    CHECK(a1, 0x80000000)
    or   a1, s1, s3;    CHECK(a1, 0x80000005)
    and  a1, s2, s3;    CHECK(a1, 5)

    slt  a1, s1, s0;    CHECK(a1, 1)            # INT_MIN < INT_MAX signed
    sltu a1, s1, s0;    CHECK(a1, 0)            # but not unsigned
    slt  a1, s2, zero;  CHECK(a1, 1)
    sltu a1, zero, s2;  CHECK(a1, 1)
    slt  a1, s3, s3;    CHECK(a1, 0)

    li   t0, 33                                 # only low 5 bits count
    sll  a1, s3, t0;    CHECK(a1, 10)
    srl  a1, s1, t0;    CHECK(a1, 0x40000000)
    sra  a1, s1, t0;    CHECK(a1, 0xc0000000)
    li   t0, 32                                 # 32 behaves like 0
    sll  a1, s3, t0;    CHECK(a1, 5)
    sra  a1, s1, t0;    CHECK(a1, 0x80000000)
    li   t0, -1                                 # low 5 bits = 31
    srl  a1, s1, t0;    CHECK(a1, 1)
    li   t0, 31
    sll  a1, s3, t0;    CHECK(a1, 0x80000000)
    srl  a1, s2, t0;    CHECK(a1, 1)
    sra  a1, s2, t0;    CHECK(a1, -1)
    sra  a1, s0, t0;    CHECK(a1, 0)

    addi a1, s0, 1;     CHECK(a1, 0x80000000)
    addi a1, zero, -2048; CHECK(a1, -2048)
    addi a1, zero, 2047;  CHECK(a1, 2047)
    slti a1, s2, 0;     CHECK(a1, 1)
    slti a1, s3, -1;    CHECK(a1, 0)
    sltiu a1, s3, -1;   CHECK(a1, 1)            # imm sign-extends, then unsigned
    sltiu a1, s2, -1;   CHECK(a1, 0)
    sltiu a1, zero, 1;  CHECK(a1, 1)            # seqz idiom
    xori a1, s3, -1;    CHECK(a1, -6)           # not idiom
    ori  a1, s1, 0x7ff; CHECK(a1, 0x800007ff)
    andi a1, s2, -2048; CHECK(a1, 0xfffff800)
    slli a1, s3, 31;    CHECK(a1, 0x80000000)
    srli a1, s1, 4;     CHECK(a1, 0x08000000)
    srai a1, s1, 4;     CHECK(a1, 0xf8000000)
    srai a1, s1, 0;     CHECK(a1, 0x80000000)
TEST_END
