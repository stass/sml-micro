/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The console: the UART that Zephyr's board names its console, polled, so the
 * same calls serve the engine thread and the fatal error's hook, in which no
 * interrupt comes.
 */

#include <zephyr/device.h>
#include <zephyr/devicetree.h>
#include <zephyr/drivers/uart.h>
#include <zephyr/kernel.h>

#include "smlm_zephyr.h"

static const struct device *const smlm_zephyr_console =
    DEVICE_DT_GET(DT_CHOSEN(zephyr_console));

/* The time of two bytes on the line, of ten bits each. */
#define	SMLM_ZEPHYR_DRAIN_US	(2 * 10 * 1000000 / \
	DT_PROP(DT_CHOSEN(zephyr_console), current_speed) + 1)

void
smlm_zephyr_put(char byte)
{
	uart_poll_out(smlm_zephyr_console, (unsigned char)byte);
}

void
smlm_zephyr_discard(void)
{
	unsigned char byte;

	while (uart_poll_in(smlm_zephyr_console, &byte) == 0)
		;
}

/* The runner's deadline, not the firmware, bounds this wait. */
void
smlm_zephyr_get(uint8_t *bytes, size_t length)
{
	for (size_t i = 0; i < length; i++)
		while (uart_poll_in(smlm_zephyr_console, &bytes[i]) != 0)
			;
}

/* The driver starts a byte only when the one before it has gone. */
void
smlm_zephyr_drain(void)
{
	k_busy_wait(SMLM_ZEPHYR_DRAIN_US);
}
