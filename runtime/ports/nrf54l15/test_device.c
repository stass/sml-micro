/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A device for the port's test firmware, on the GRTC's channel DEVICE.
 * Built only into the test firmware that needs one; no other firmware has
 * it.
 */

#include <stdbool.h>
#include <stdint.h>

#include "nrf.h"

#include "grtc.h"
#include "nrf54l15_grtc.h"
#include "test_device.h"

/*
 * Channel DEVICE raising its event at at; its line's priority is set by
 * smlm_nrf54l15_clock_start.
 */
void
smlm_nrf54l15_device_at(uint64_t at)
{
	volatile NRF_GRTC_CC_Type *cc = &NRF_GRTC_S->CC[SMLM_NRF54L15_CC_DEVICE];
	smlm_nrf54l15_compare_t compare = smlm_nrf54l15_compare(at,
	    SMLM_NRF54L15_GRTC_LIMIT);

	cc->CCL = compare.low;
	smlm_nrf54l15_compare_clear(SMLM_NRF54L15_CC_DEVICE,
	    SMLM_NRF54L15_IRQ_DEVICE);
	NRF_GRTC_S->SMLM_NRF54L15_INTENSET_DEVICE =
	    1u << SMLM_NRF54L15_CC_DEVICE;
	NVIC_EnableIRQ(SMLM_NRF54L15_IRQ_DEVICE);
	if (compare.armed)
		cc->CCH = compare.high;
	__DSB();
	__ISB();
}

bool
smlm_nrf54l15_device_fired(void)
{
	if (NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_DEVICE] == 0)
		return (false);
	NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_DEVICE] = 0;
	(void)NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_DEVICE];
	__DSB();
	return (true);
}

void
smlm_nrf54l15_device_off(void)
{
	NRF_GRTC_S->CC[SMLM_NRF54L15_CC_DEVICE].CCEN =
	    GRTC_CC_CCEN_ACTIVE_Disable << GRTC_CC_CCEN_ACTIVE_Pos;
	NRF_GRTC_S->SMLM_NRF54L15_INTENCLR_DEVICE =
	    1u << SMLM_NRF54L15_CC_DEVICE;
	NVIC_DisableIRQ(SMLM_NRF54L15_IRQ_DEVICE);
	__DSB();
	__ISB();
	smlm_nrf54l15_compare_clear(SMLM_NRF54L15_CC_DEVICE,
	    SMLM_NRF54L15_IRQ_DEVICE);
}

void
smlm_nrf54l15_device_line(bool on)
{
	if (on)
		NVIC_EnableIRQ(SMLM_NRF54L15_IRQ_DEVICE);
	else
		NVIC_DisableIRQ(SMLM_NRF54L15_IRQ_DEVICE);
	__DSB();
	__ISB();
}
