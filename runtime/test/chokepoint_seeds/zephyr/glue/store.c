/* SPDX-License-Identifier: BSD-2-Clause */
/* Writes flash, which the port leaves to Zephyr's own code. */
#include <zephyr/kernel.h>

extern int flash_area_write(const void *area, long at, const void *from,
    unsigned long bytes);
