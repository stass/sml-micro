/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What the nRF52840's devicetree and kernel must be for the port. */

#include <zephyr/devicetree.h>
#include <zephyr/kernel.h>
#include <zephyr/sys/util.h>

#include "board.h"
#include "channel_pad.h"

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

#ifdef CONFIG_PWM
/*
 * The devicetree's channels are the outputs of the board's table, in its order,
 * each held high, which is dark, from the first configuration of its pad on.
 */
#define	DARK_CHANNEL_IS(n, pad)						\
	(CHANNEL_IS(n, pad) && DT_PROP(CHANNEL_GROUP(n), nordic_invert))

BUILD_ASSERT(DT_PROP_LEN(DT_PATH(zephyr_user), pwms) ==
    SMLM_ZEPHYR_PWM_OUTPUTS, "the devicetree's PWM channels");
BUILD_ASSERT(DARK_CHANNEL_IS(0, SMLM_ZEPHYR_LD2_RED), "the red PWM channel");
BUILD_ASSERT(DARK_CHANNEL_IS(1, SMLM_ZEPHYR_LD2_GREEN), "the green PWM channel");
BUILD_ASSERT(DARK_CHANNEL_IS(2, SMLM_ZEPHYR_LD2_BLUE), "the blue PWM channel");
#endif
