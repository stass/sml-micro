/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The vector table of a firmware that has none of its own: the initial stack
 * pointer, the system exceptions of Armv8-M, the input pins' lines and the
 * timer's, the last one the port drives.  No other line is enabled, so the table
 * gives none an entry.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "vectors.h"

[[gnu::section(".vectors")]]
const smlm_alif_hp_vector
    smlm_alif_hp_vectors[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER) + 1] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)smlm_alif_hp_stack_top,
	[1] = smlm_alif_hp_reset,
	SMLM_ALIF_HP_EXCEPTION_VECTORS,
	SMLM_ALIF_HP_INPUT_VECTORS,
	[SMLM_ALIF_HP_VECTOR(SMLM_ALIF_HP_IRQ_TIMER)] = smlm_alif_hp_timer_irq,
};
