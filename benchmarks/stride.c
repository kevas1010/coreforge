/* stride: touch one word every 64 bytes across 16 KB, eight times.
 *
 * Each access lands 64 bytes past the last one, so with 16-byte cache
 * lines no two accesses share a line, and 16 KB is far bigger than a 1 KB
 * cache. Almost every access will miss once there is a cache. Each touch
 * is a load and a store (read-modify-write). */
#include "bench.h"

#define BYTES  16384
#define STRIDE 64                  /* bytes between accesses */
#define STEP   (STRIDE / 4)        /* the same distance in words */
#define SLOTS  (BYTES / STRIDE)    /* 256 words touched per pass */
#define PASSES 8

static uint32_t buf[BYTES / 4];

int main(void)
{
    for (uint32_t p = 1; p <= PASSES; p++) {
        for (uint32_t i = 0; i < BYTES / 4; i += STEP)
            buf[i] += p;
        BARRIER();
    }

    uint32_t sum = 0;
    for (uint32_t i = 0; i < BYTES / 4; i += STEP)
        sum += buf[i];

    /* SLOTS * (1 + 2 + ... + PASSES) */
    return bench_report("stride", sum, 9216u);
}
