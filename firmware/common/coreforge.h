/* CoreForge bare-metal helpers. */
#ifndef COREFORGE_H
#define COREFORGE_H

#include <stdint.h>

#define CF_CONSOLE (*(volatile uint32_t *)0x10000000u)

static inline void cf_putc(char c) { CF_CONSOLE = (uint32_t)(uint8_t)c; }

static inline void cf_puts(const char *s)
{
    while (*s) cf_putc(*s++);
}

#endif
