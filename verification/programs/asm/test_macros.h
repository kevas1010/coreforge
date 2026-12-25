# CoreForge directed-test macros.
#
# Convention: gp (x3) holds the current check number. On the first failed
# check the program jumps to `fail`, which ends with a0 = gp. If every check
# passes, the program ends with a0 = 0. Either way it stops with ECALL.
# t6 (x31) is reserved as the scratch register for expected values.

#define TEST_START          \
    .section .text.init;    \
    .globl _start;          \
_start:                     \
    li gp, 0;

#define CHECK(reg, expected) \
    addi gp, gp, 1;          \
    li   t6, expected;       \
    bne  reg, t6, fail;

#define TEST_END            \
pass:                       \
    li a0, 0;               \
    ecall;                  \
fail:                       \
    mv a0, gp;              \
    ecall;
