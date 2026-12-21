/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The one start of the GRTC's system counter, the engine's clock, at boot,
 * with the priorities of the GRTC's interrupt lines the port uses.
 *
 * The engine's clock needs no extension of its own only because the counter
 * is never cleared, stopped or turned off once started: it then stays below
 * 2^52 while the device can be powered.  This file is the only source the
 * build lets name the counter's enable, its clear or stop task or a shortcut
 * to the clear (chokepoint_check.rb, rule counter), so a second site fails
 * the build rather than waiting for review.
 */

#include "nrf.h"

#include "nrf54l15.h"
#include "nrf54l15_grtc.h"

void
smlm_nrf54l15_clock_start(void)
{
	/*
	 * The datasheet asks for a sleep timeout longer than the wake time
	 * plus a guard of at least one cycle of the 32.768 kHz clock; the
	 * reset values (0 and 1) do not hold that.
	 */
	static_assert(SMLM_NRF54L15_GRTC_TIMEOUT >
	    SMLM_NRF54L15_GRTC_WAKETIME + 1, "sleep timeout too short");

	NRF_GRTC_S->WAKETIME = SMLM_NRF54L15_GRTC_WAKETIME;
	NRF_GRTC_S->TIMEOUT = SMLM_NRF54L15_GRTC_TIMEOUT;
	NRF_GRTC_S->MODE = (GRTC_MODE_SYSCOUNTEREN_Enabled <<
	    GRTC_MODE_SYSCOUNTEREN_Pos) | (GRTC_MODE_AUTOEN_CpuActive <<
	    GRTC_MODE_AUTOEN_Pos);
	NRF_GRTC_S->TASKS_START = 1;
	NVIC_SetPriority(SMLM_NRF54L15_IRQ_ALARM, 0);
	NVIC_SetPriority(SMLM_NRF54L15_IRQ_DEVICE, 1);
	NVIC_SetPriority(SMLM_NRF54L15_IRQ_WAKE, 2);
	__DSB();
}
