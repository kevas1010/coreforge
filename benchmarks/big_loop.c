/* big_loop: the same 4096 xorshift steps as small_loop.c, with 128 steps
 * written out in the loop body and 32 trips around it.
 *
 * Each step is 6 instructions, so the body is about 768 instructions
 * (around 3 KB of code), three times the size of a 1 KB instruction cache.
 * Every trip around the loop fetches code that was pushed out of the cache
 * on the trip before, so fetch misses dominate once there is a cache.
 * Same answer as small_loop, so any difference in cycles is code size. */
#include "bench.h"

#define STEP()   do { x ^= x << 13; x ^= x >> 17; x ^= x << 5; } while (0)
#define STEP4()  do { STEP(); STEP(); STEP(); STEP(); } while (0)
#define STEP16() do { STEP4(); STEP4(); STEP4(); STEP4(); } while (0)
#define STEP128() do { STEP16(); STEP16(); STEP16(); STEP16(); \
                       STEP16(); STEP16(); STEP16(); STEP16(); } while (0)

#define TRIPS 32   /* 32 x 128 = 4096 steps */

static volatile uint32_t seed = 2463534242u;

int main(void)
{
    uint32_t x = seed;
    for (int i = 0; i < TRIPS; i++)
        STEP128();
    return bench_report("big_loop", x, 0xebccff9bu);
}
