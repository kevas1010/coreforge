# CoreForge C runtime start-up.
# Sets the stack and global pointers, zeroes .bss, calls main, then ends the
# simulation with ECALL. The return value of main is left in a0, where the
# testbench reads it (0 = pass).
    .section .text.init
    .globl _start
_start:
    la      sp, __stack_top
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    la      t0, __bss_start
    la      t1, __bss_end
1:  bgeu    t0, t1, 2f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       1b
2:  call    main
    ecall
3:  j       3b
