/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A thread at the engine's priority, which its firmware's list has not. */

#include <zephyr/kernel.h>

static void
wait(void *a, void *b, void *c)
{
	ARG_UNUSED(a);
	ARG_UNUSED(b);
	ARG_UNUSED(c);
	k_sleep(K_FOREVER);
}

K_THREAD_DEFINE(seed, 512, wait, NULL, NULL, NULL,
    K_LOWEST_APPLICATION_THREAD_PRIO, 0, 0);
