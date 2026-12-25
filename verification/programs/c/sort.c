/* Insertion sort plus a checksum. Exercises compiler-generated code: stack
 * frames, loops, loads/stores of every width, and function calls.
 * Returns 0 on success, a small non-zero code on failure. */
#include <stdint.h>
#include "coreforge.h"

static int32_t data[16] = {9, -3, 27, 0, 14, -100, 5, 5, 81, -7, 2, 64, -1, 33, 12, 1};
static const char hex[] = "0123456789abcdef";

static void sort(int32_t *a, int n)
{
    for (int i = 1; i < n; i++) {
        int32_t key = a[i];
        int j = i - 1;
        while (j >= 0 && a[j] > key) {
            a[j + 1] = a[j];
            j--;
        }
        a[j + 1] = key;
    }
}

static void put_hex(uint32_t v)
{
    for (int s = 28; s >= 0; s -= 4)
        cf_putc(hex[(v >> s) & 0xf]);
}

int main(void)
{
    sort(data, 16);
    for (int i = 1; i < 16; i++)
        if (data[i - 1] > data[i])
            return 1;

    uint32_t sum = 0;
    for (int i = 0; i < 16; i++)
        sum = (sum << 3) ^ (sum >> 29) ^ (uint32_t)data[i];

    uint8_t bytes[4] = {0x12, 0x34, 0x56, 0x78};
    uint16_t half = (uint16_t)(bytes[1] << 8 | bytes[0]);
    if (half != 0x3412)
        return 2;

    cf_puts("sort ok, checksum=0x");
    put_hex(sum);
    cf_putc('\n');
    return 0;
}
