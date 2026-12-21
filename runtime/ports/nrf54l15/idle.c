/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The host loop's doorbell and its race-free idle on the nRF54L15.  The
 * engine neither calls nor sees either.
 *
 * Whoever gives the loop work while it may sleep makes the work visible and
 * then rings the doorbell, a release store.  The loop clears it, an
 * acquire exchange, before each run, so the run's observation sees what
 * every ring it removed published.
 *
 * The idle masks interrupts (PRIMASK), tests the doorbell, reads the
 * counter against the wake time, and sleeps only if neither has come.  An
 * interrupt that arrives after the tests cannot run its handler before the
 * sleep, but it is pending, and a pending interrupt that would preempt if
 * PRIMASK were clear ends WFI, so the sleep returns at once and the handler
 * runs when the mask is lifted.  Compare channel WAKE, armed only inside
 * the masked sleep, ends it at the wake time; its handler only clears its
 * event.  The idle may return early, on any interrupt; the loop runs the
 * engine again, which is harmless.
 */

#include <stdatomic.h>
#include <stdint.h>

#include "nrf.h"

#include "grtc.h"
#include "nrf54l15.h"
#include "nrf54l15_grtc.h"

/* Rung by handlers, cleared by the host loop: a port's static. */
static _Atomic uint32_t doorbell;

void
smlm_nrf54l15_doorbell_ring(void)
{
	atomic_store_explicit(&doorbell, 1, memory_order_release);
}

void
smlm_nrf54l15_doorbell_clear(void)
{
	(void)atomic_exchange_explicit(&doorbell, 0, memory_order_acquire);
}

void
smlm_nrf54l15_wake_irq(void)
{
	NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_WAKE] = 0;
	(void)NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_WAKE];
	__DSB();
}

/* Arms channel WAKE for wake, sleeps, disarms it; interrupts are masked. */
static void
sleep_until(uint64_t wake)
{
	volatile NRF_GRTC_CC_Type *cc = &NRF_GRTC_S->CC[SMLM_NRF54L15_CC_WAKE];
	smlm_nrf54l15_compare_t compare = smlm_nrf54l15_compare(wake,
	    SMLM_NRF54L15_GRTC_LIMIT);

	if (compare.armed) {
		cc->CCL = compare.low;
		smlm_nrf54l15_compare_clear(SMLM_NRF54L15_CC_WAKE,
		    SMLM_NRF54L15_IRQ_WAKE);
		NRF_GRTC_S->SMLM_NRF54L15_INTENSET_WAKE =
		    1u << SMLM_NRF54L15_CC_WAKE;
		NVIC_EnableIRQ(SMLM_NRF54L15_IRQ_WAKE);
		cc->CCH = compare.high;
	}
	__DSB();
	__WFI();
	cc->CCEN = GRTC_CC_CCEN_ACTIVE_Disable << GRTC_CC_CCEN_ACTIVE_Pos;
	NRF_GRTC_S->SMLM_NRF54L15_INTENCLR_WAKE = 1u << SMLM_NRF54L15_CC_WAKE;
	NVIC_DisableIRQ(SMLM_NRF54L15_IRQ_WAKE);
	smlm_nrf54l15_compare_clear(SMLM_NRF54L15_CC_WAKE,
	    SMLM_NRF54L15_IRQ_WAKE);
}

void
smlm_nrf54l15_idle_until(uint64_t wake)
{
	uint32_t primask = __get_PRIMASK();

	__disable_irq();
	if (atomic_load_explicit(&doorbell, memory_order_acquire) == 0 &&
	    smlm_nrf54l15_now() < wake)
		sleep_until(wake);
	__set_PRIMASK(primask);
	__ISB();
}
