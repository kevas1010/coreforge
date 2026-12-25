/* seq_sum: walk a 4 KB array in address order, four times.
 *
 * Every load is the word right after the previous one, so this is the
 * friendliest pattern for a cache: one miss brings in a whole line and the
 * next few loads hit it. */
#include "bench.h"

#define N      1024   /* 1024 words = 4 KB */
#define PASSES 4

static uint32_t a[N];

int main(void)
{
    for (uint32_t i = 0; i < N; i++)
        a[i] = 3 * i + 1;
    BARRIER();

    uint32_t sum = 0;
    for (int p = 0; p < PASSES; p++) {
        for (uint32_t i = 0; i < N; i++)
            sum += a[i];
        BARRIER();   /* so GCC can't sum once and multiply by PASSES */
    }

    /* PASSES * sum(3i + 1) for i = 0..1023 */
    return bench_report("seq_sum", sum, 6289408u);
}
