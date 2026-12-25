/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Seed: a handler that changes a register of the FPU and tells no one. */

#include <zephyr/kernel.h>

void	__real_smlm_zephyr_write_registers(void);
void	__wrap_smlm_zephyr_write_registers(void);

void
__wrap_smlm_zephyr_write_registers(void)
{
	__real_smlm_zephyr_write_registers();
	/* The compiler is not told, so it saves nothing. */
	if (k_is_in_isr())
		__asm__ volatile ("vmov.f32 s20, #1.0");
}
