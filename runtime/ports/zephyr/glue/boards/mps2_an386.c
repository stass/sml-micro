/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* QEMU's machine: it starts anew for each run, and has nothing to prepare. */

#include "smlm_zephyr.h"

smlm_zephyr_boot_t
smlm_zephyr_board_boot(void)
{
	return ((smlm_zephyr_boot_t){ .reset_reasons = 0 });
}

bool
smlm_zephyr_board_reset_ready(void)
{
	return (true);
}
