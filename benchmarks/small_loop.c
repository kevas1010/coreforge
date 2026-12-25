/* small_loop: 4096 steps of a xorshift random number generator, one step
 * per loop iteration.
 *
 * The loop body is a handful of instructions and touches no data memory,
 * so it fits in any instruction cache. This is the best case: after the
 * first iteration, every fetch would hit.
 *
 * big_loop.c computes exactly the same value with the loop body copied 128
 * times. Comparing the two shows the cost of code size on its own. */
#include "bench.h"

#define STEPS 4096

/* Read once at the start, so GCC can't run the loop at compile time. */
static volatile uint32_t seed = 2463534242u;

int main(void)
{
    uint32_t x = seed;
    for (int i = 0; i < STEPS; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
    }
    return bench_report("small_loop", x, 0xebccff9bu);
}
