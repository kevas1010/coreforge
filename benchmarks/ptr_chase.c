/* ptr_chase: follow a linked list whose nodes are scattered over 8 KB.
 *
 * The address of each load comes from the load before it, so nothing can
 * be fetched early: every miss is paid in full. That's the worst case for
 * memory latency. In the pipeline today, each step is also a load-use
 * stall, because the next load needs the pointer the last one returned.
 *
 * The visiting order comes from x -> (5x + 3) mod 256. That formula visits
 * all 256 values once before repeating (a full-period LCG), so the list is
 * one loop through every node, in a scrambled order, built with no
 * multiply or divide. */
#include "bench.h"

#define N    256   /* 256 nodes x 32 bytes = 8 KB */
#define LAPS 8

struct node {
    struct node *next;
    uint32_t     val;
    uint32_t     pad[6];   /* pad to 32 bytes so each node gets its own line */
};

static struct node nodes[N];

int main(void)
{
    uint32_t x = 0;
    for (uint32_t k = 0; k < N; k++) {
        uint32_t nx = (5 * x + 3) & (N - 1);
        nodes[x].next = &nodes[nx];
        nodes[x].val = k;
        x = nx;
    }
    BARRIER();

    struct node *p = &nodes[0];
    uint32_t sum = 0;
    for (int lap = 0; lap < LAPS; lap++) {
        for (int k = 0; k < N; k++) {
            sum += p->val;
            p = p->next;
        }
        if (p != &nodes[0])   /* a full lap must end where it started */
            return 1;
    }

    /* LAPS * (0 + 1 + ... + 255) */
    return bench_report("ptr_chase", sum, 261120u);
}
