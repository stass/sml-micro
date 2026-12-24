/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The host loop's doorbell and its race-free idle on the RP2040.  The engine
 * neither calls nor sees either.
 *
 * Whoever gives the loop work while it may sleep makes the work visible and
 * then rings the doorbell, a release store.  The loop clears it, an acquire
 * exchange, before each run, so the run's observation sees what every ring
 * it removed published.
 *
 * The idle feeds the watchdog, as the host loop's pass does, and sleeps no
 * longer than a part of the watchdog's period, so a loop with nothing to do
 * comes back in time for its next feed.  It masks interrupts, tests the
 * doorbell and arms the wake's alarm; if the time passed meanwhile the
 * alarm's interrupt is pending already.  Then it sleeps.  An interrupt that
 * arrives after the tests cannot run its handler before the sleep, but it is
 * pending, and a pending interrupt that would preempt if interrupts were
 * unmasked ends WFI, so the sleep returns at once and the handler runs when
 * the mask is lifted.  The wake's own line is on only inside the masked
 * sleep, so its handler never runs.  The idle may return early, on any
 * interrupt; the loop runs the engine again, which is harmless.
 *
 * A sleep that nothing ended would end by the watchdog, whose tick runs on
 * while the core sleeps.
 */

#include <stdatomic.h>
#include <stdint.h>

#include "hardware/structs/nvic.h"
#include "hardware/structs/timer.h"
#include "hardware/sync.h"

#include "rp2040.h"
#include "timer.h"

/* The longest sleep, well inside the watchdog's period of about 8 s. */
#define LONGEST_US	1000000u

/* Rung by handlers, cleared by the host loop: a port's static. */
static _Atomic uint32_t doorbell;

void
smlm_rp2040_doorbell_ring(void)
{
	atomic_store_explicit(&doorbell, 1, memory_order_release);
}

void
smlm_rp2040_doorbell_clear(void)
{
	(void)atomic_exchange_explicit(&doorbell, 0, memory_order_acquire);
}

/* Sleeps until at or any interrupt; interrupts are masked. */
static void
sleep_until(uint64_t at)
{
	const uint32_t line = SMLM_RP2040_ALARM_LINE(SMLM_RP2040_ALARM_WAKE);

	smlm_rp2040_alarm_arm(SMLM_RP2040_ALARM_WAKE, at);
	hw_set_bits(&timer_hw->inte, 1u << SMLM_RP2040_ALARM_WAKE);
	nvic_hw->iser = line;
	__dsb();
	__wfi();
	hw_clear_bits(&timer_hw->inte, 1u << SMLM_RP2040_ALARM_WAKE);
	nvic_hw->icer = line;
	__dsb();
	__isb();
	smlm_rp2040_alarm_off(SMLM_RP2040_ALARM_WAKE);
}

void
smlm_rp2040_idle_until(uint64_t wake)
{
	uint32_t mask;

	smlm_rp2040_feed();
	mask = save_and_disable_interrupts();
#ifndef SMLM_RP2040_SEED_SLEEP_UNBOUNDED
	if (wake > smlm_rp2040_now_us() + LONGEST_US)
		wake = smlm_rp2040_now_us() + LONGEST_US;
#endif
	if (atomic_load_explicit(&doorbell, memory_order_acquire) == 0)
		sleep_until(wake);
	restore_interrupts(mask);
	__isb();
}
