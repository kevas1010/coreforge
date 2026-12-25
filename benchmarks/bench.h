/* Shared helpers for the memory benchmarks.
 *
 * Each benchmark computes a checksum, compares it with a value worked out
 * ahead of time, prints "<name> ok, checksum=0x..." on the console and
 * returns 0. A wrong checksum returns 1, so the program checks itself even
 * without the lock-step comparison. */
#ifndef BENCH_H
#define BENCH_H

#include <stdint.h>
#include "coreforge.h"

/* Compiler barrier: tells GCC that memory may have changed here, so it
 * can't skip the loads after it or work the answer out at compile time.
 * It emits no instructions. */
#define BARRIER() __asm__ volatile("" ::: "memory")

static inline void bench_put_hex(uint32_t v)
{
    static const char hex[] = "0123456789abcdef";
    for (int s = 28; s >= 0; s -= 4)
        cf_putc(hex[(v >> s) & 0xf]);
}

static inline int bench_report(const char *name, uint32_t got, uint32_t want)
{
    if (got != want)
        return 1;
    cf_puts(name);
    cf_puts(" ok, checksum=0x");
    bench_put_hex(got);
    cf_putc('\n');
    return 0;
}

#endif
