/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Seed: the core's memory protection turned off before the engine runs. */

#include <zephyr/kernel.h>

#include <cmsis_core.h>

int
main(void)
{
	MPU->CTRL = 0;
	__DSB();
	__ISB();
	return (0);
}
