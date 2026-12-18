/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The host loop's doorbell and its race-free idle (design section 14, "The
 * host loop").  The engine neither calls nor sees either.
 *
 * Whoever gives the loop work while it may sleep makes the work visible and
 * then rings the doorbell, a release store.  The loop clears it, an
 * acquire exchange, before each run, so the run's observation sees what
 * every ring it removed published.
 *
 * The idle tests the doorbell and the clock and sleeps with interrupts
 * masked (PRIMASK): an interrupt that arrives after the test cannot run
 * its handler before the sleep, but it is pending, and a pending interrupt
 * ends WFI even while PRIMASK masks it, so the sleep returns at once and
 * the handler runs when the mask is lifted.  System timer 1 wakes the
 * sleep at the wake time; it is armed only inside the sleep, and its
 * handler only lowers its line.  The idle may return early, on any
 * interrupt; the loop runs the engine again, which is harmless.
 */

#include <stdatomic.h>
#include <stdint.h>

#include "an547.h"

/* Rung by handlers, cleared by the host loop: a port's static. */
static _Atomic uint32_t doorbell;

void
smlm_an547_doorbell_ring(void)
{
	atomic_store_explicit(&doorbell, 1, memory_order_release);
}

void
smlm_an547_doorbell_clear(void)
{
	(void)atomic_exchange_explicit(&doorbell, 0, memory_order_acquire);
}

void
smlm_an547_wake_irq(void)
{
	smlm_an547_timer(1)->ctl = 0;
	__builtin_arm_dsb(0xf);
}

/* Arms timer 1 for wake, sleeps, disarms it; interrupts are masked. */
static void
sleep_until(uint64_t wake)
{
	smlm_an547_timer_t *timer = smlm_an547_timer(1);

	if (wake != SMLM_NEVER) {
		timer->cval_lo = (uint32_t)wake;
		timer->cval_hi = (uint32_t)(wake >> 32);
		timer->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
		*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_WAKE;
	}
	__builtin_arm_dsb(0xf);
	__builtin_arm_wfi();
	timer->ctl = 0;
	__builtin_arm_dsb(0xf);
	*smlm_an547_nvic_icer = 1u << SMLM_AN547_IRQ_WAKE;
	*smlm_an547_nvic_icpr = 1u << SMLM_AN547_IRQ_WAKE;
}

void
smlm_an547_idle_until(uint64_t wake)
{
	uint32_t primask;

	/* No C form reads or sets PRIMASK; CPSID needs no barrier after it. */
	__asm__ volatile ("mrs %0, primask" : "=r"(primask));
	__asm__ volatile ("cpsid i" : : : "memory");
	if (atomic_load_explicit(&doorbell, memory_order_acquire) == 0 &&
	    smlm_an547_now() < wake)
		sleep_until(wake);
	__asm__ volatile ("msr primask, %0" : : "r"(primask) : "memory");
	__builtin_arm_isb(0xf);
}
