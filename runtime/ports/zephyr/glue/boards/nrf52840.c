/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What the nRF52840's devicetree and kernel must be for the port. */

#include <zephyr/devicetree.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/util.h>

/*
 * A tick is one of the counter that counts while the chip sleeps: a faster
 * kernel would name times that the counter cannot tell apart.
 */
BUILD_ASSERT(CONFIG_SYS_CLOCK_TICKS_PER_SEC ==
    DT_PROP(DT_NODELABEL(rtc1), clock_frequency), "the kernel's tick");

#ifdef CONFIG_SMLMICRO_PINS
#define	PORT(n)		DT_PHANDLE_BY_IDX(DT_PATH(zephyr_user), ports, n)
BUILD_ASSERT(DT_PROP_LEN(DT_PATH(zephyr_user), ports) == 2 &&
    DT_PROP(PORT(0), port) == 0 && DT_PROP(PORT(1), port) == 1,
    "the devicetree's ports");
#endif
