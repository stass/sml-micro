/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The engine's thread raised above the priority its firmware's list has. */

#include <zephyr/kernel.h>

extern const k_tid_t smlmicro;

int
main(void)
{
	k_thread_priority_set(smlmicro, K_LOWEST_APPLICATION_THREAD_PRIO - 1);
	return (0);
}
