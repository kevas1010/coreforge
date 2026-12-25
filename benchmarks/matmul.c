/* matmul: 16 x 16 integer matrix multiply, a mixed workload.
 *
 * Row-by-column access: A is read along a row (sequential), B down a
 * column (a 64-byte stride), and C is written once per element.
 *
 * RV32I has no multiply instruction. mul32 below does shift-and-add,
 * which is what libgcc's __mulsi3 does. It's written out here so the
 * benchmark doesn't depend on which libgcc variants the toolchain ships.
 * The values are kept between 0 and 7, so each multiply is a few loop
 * iterations. */
#include "bench.h"

#define N 16

static uint32_t A[N][N], B[N][N], C[N][N];

static __attribute__((noinline)) uint32_t mul32(uint32_t a, uint32_t b)
{
    uint32_t r = 0;
    while (b) {
        if (b & 1)
            r += a;
        a <<= 1;
        b >>= 1;
    }
    return r;
}

int main(void)
{
    for (uint32_t i = 0; i < N; i++)
        for (uint32_t j = 0; j < N; j++) {
            A[i][j] = (i + j) & 7;
            B[i][j] = (i ^ j) & 7;
        }
    BARRIER();

    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            uint32_t acc = 0;
            for (int k = 0; k < N; k++)
                acc += mul32(A[i][k], B[k][j]);
            C[i][j] = acc;
        }
    BARRIER();

    /* djb2-style hash over C, written with a shift so it needs no multiply */
    uint32_t h = 5381;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++)
            h = ((h << 5) + h) + C[i][j];

    /* Worked out ahead of time with the same formulas in Python. */
    return bench_report("matmul", h, 0xf7bb3905u);
}
