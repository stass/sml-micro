/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The write that keeps the peripheral power domain on taken back, for a run
 * beside one that has it.
 */

#include <nrfx.h>
#include <zephyr/init.h>

#define	FORCE_ON	((volatile uint32_t *)0x500CAC04u)

static int
let_peripheral_domain_go(void)
{
	*FORCE_ON = 0;
	return (0);
}

SYS_INIT(let_peripheral_domain_go, PRE_KERNEL_1, 0);
