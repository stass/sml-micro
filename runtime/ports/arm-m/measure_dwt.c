/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The start of the core's own cycle counter (measure_dwt.h). */

#include "measure.h"

void
smlm_measure_cycles_start(void)
{
	CoreDebug->DEMCR |= CoreDebug_DEMCR_TRCENA_Msk;
#ifndef SMLM_MEASURE_SEED_CYCDISS
	DWT->CTRL = (DWT->CTRL & ~DWT_CTRL_CYCDISS_Msk) |
	    DWT_CTRL_CYCCNTENA_Msk;
#else
	/* Seeded fault: the counter disabled in Secure state. */
	DWT->CTRL |= DWT_CTRL_CYCDISS_Msk | DWT_CTRL_CYCCNTENA_Msk;
#endif
	__DSB();
	__ISB();
}
