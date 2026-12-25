/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a person sees of a failure on a board with no console: flashes of the
 * first light that the devicetree names, in groups with a pause between them, while
 * the others, which the program may have left lit, are dark.  It
 * waits by the core's own count, since it runs with interrupts masked and with
 * a kernel that may have failed.
 */

#include <zephyr/devicetree.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/irq.h>
#include <zephyr/kernel.h>

#include "app.h"

#define	LIT_US		150000
#define	DARK_US		250000
#define	PAUSE_US	1500000

#define	LIGHT(node, property, n)	GPIO_DT_SPEC_GET_BY_IDX(node, property, n),

static const struct gpio_dt_spec lights[] = {
	DT_FOREACH_PROP_ELEM(DT_PATH(zephyr_user), failure_gpios, LIGHT)
};

void
smlm_zephyr_app_failed(uint32_t flashes)
{
	const struct gpio_dt_spec *const light = &lights[0];

	(void)irq_lock();
	/* Before their driver is ready a fault has no light, and halts dark. */
	for (size_t i = 0; i < ARRAY_SIZE(lights); i++)
		if (gpio_is_ready_dt(&lights[i]))
			(void)gpio_pin_configure_dt(&lights[i],
			    GPIO_OUTPUT_INACTIVE);
	for (;;) {
		for (uint32_t i = 0; i < flashes; i++) {
			(void)gpio_pin_set_dt(light, 1);
			k_busy_wait(LIT_US);
			(void)gpio_pin_set_dt(light, 0);
			k_busy_wait(DARK_US);
		}
		k_busy_wait(PAUSE_US);
	}
}
