/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's clock and its one alarm on the AN547 (design section 14,
 * "The clock" and "The alarm").
 *
 * The clock is the SSE-300 system counter, which counts SYSCLK cycles,
 * 32 MHz on this machine, in 64 bits, so it needs no extension: from zero
 * it reaches 2^62 - 1 after some 4,500 years.  Reset starts it and nothing
 * stops it.  It is read as two 32-bit words, so smlm_an547_now() reads the
 * high word before and after the low one and reads again when a carry
 * changed it in between: the count only grows, so an unchanged high word
 * brackets a low word of the same epoch.
 *
 * The alarm is system timer 0 comparing the counter with the time armed.
 * While the timer is enabled and unmasked its interrupt line is high for
 * as long as the count is at or past that time, so a time that has already
 * passed fires at once with no test of the clock here, and arming never
 * races the clock.  Arming disables the timer, writes the time and enables
 * it; the last write is complete before smlm_an547_alarm() returns, so the
 * engine's next hand-out of fuel comes after the arming it relies on.
 *
 * The handler preempts the engine thread anywhere, arming included.  It
 * acts only on a timer that is enabled and whose condition holds (ISTATUS): it disables the timer, which lowers the line, and
 * requests the stop.  So at every point of an arming the handler either
 * sees the previous setting fire and answers it, or sees the timer
 * disabled and does nothing, or sees the new setting: it never disables a
 * setting it did not see fire, so no firing is lost, and an entry left
 * pending by a replaced setting requests no stop.  The one stale firing is
 * the previous setting's when it fires just as the engine replaces it,
 * which costs that run its remaining hand-outs, as design section 14
 * allows.  The handler writes nothing but the timer's control and the
 * engine's stop flag.
 */

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "an547.h"

/*
 * The engine the alarm's handler stops: set before the alarm's interrupt is
 * enabled and cleared after it is disabled, so the handler never reads it
 * null.  A port's static, because a handler takes no argument.
 */
static smlm_engine_t *_Atomic alarm_engine;

/*
 * A setting that has fired: enabled, and its condition met.  ISTATUS alone
 * is not trusted while the timer is disabled.
 */
enum {
	CTL_FIRED = SMLM_AN547_TIMER_CTL_ENABLE | SMLM_AN547_TIMER_CTL_ISTATUS,
};

static uint64_t
port_now(void *ctx)
{
	(void)ctx;
	return smlm_an547_now();
}

static void
port_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	smlm_an547_alarm(at);
}

void
smlm_an547_clock_start(void)
{
	smlm_an547_counter_control->cntcr |= SMLM_AN547_CNTCR_EN;
}

uint64_t
smlm_an547_now(void)
{
	uint32_t high, low;

	do {
		high = smlm_an547_counter_status->cntcv_hi;
		low = smlm_an547_counter_status->cntcv_lo;
	} while (smlm_an547_counter_status->cntcv_hi != high);
	return ((uint64_t)high << 32 | low);
}

void
smlm_an547_alarm(uint64_t at)
{
	smlm_an547_timer_t *timer = smlm_an547_timer(0);

	timer->ctl = 0;
	if (at != SMLM_NEVER) {
		timer->cval_lo = (uint32_t)at;
		timer->cval_hi = (uint32_t)(at >> 32);
		timer->ctl = SMLM_AN547_TIMER_CTL_ENABLE;
	}
	__builtin_arm_dsb(0xf);
}

void
smlm_an547_alarm_irq(void)
{
	smlm_an547_timer_t *timer = smlm_an547_timer(0);

	if ((timer->ctl & CTL_FIRED) != CTL_FIRED)
		return;
	timer->ctl = 0;
	smlm_request_stop(atomic_load_explicit(&alarm_engine,
	    memory_order_acquire));
	/* The line is low before the return, so the handler is not reentered. */
	__builtin_arm_dsb(0xf);
}

smlm_err
smlm_an547_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg)
{
	static const smlm_port_t port = {
		.now = port_now,
		.alarm = port_alarm,
		.tick_hz = SMLM_AN547_TICK_HZ,
	};
	smlm_engine_t *engine;
	smlm_err err;

	if (atomic_load_explicit(&alarm_engine, memory_order_relaxed) != NULL)
		return SMLM_ERR_PORT;
	err = smlm_init(&engine, arenas, count, cfg, &port);
	if (err != SMLM_OK)
		return err;
	smlm_an547_alarm(SMLM_NEVER);
	atomic_store_explicit(&alarm_engine, engine, memory_order_release);
	/* The handler runs on this core: the store comes before the enable. */
	atomic_signal_fence(memory_order_seq_cst);
	*smlm_an547_nvic_icpr = 1u << SMLM_AN547_IRQ_ALARM;
	*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_ALARM;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	*out = engine;
	return SMLM_OK;
}

/*
 * The port's share of making the arenas quiet (design section 14,
 * "Quiescence"): the alarm disarmed, its interrupt disabled so its handler
 * cannot run, and the engine forgotten.  The firmware's own interrupt
 * sources are its own to quiet.
 */
void
smlm_an547_quiesce(void)
{
	*smlm_an547_nvic_icer = 1u << SMLM_AN547_IRQ_ALARM;
	smlm_an547_alarm(SMLM_NEVER);
	__builtin_arm_isb(0xf);
	*smlm_an547_nvic_icpr = 1u << SMLM_AN547_IRQ_ALARM;
	atomic_signal_fence(memory_order_seq_cst);
	atomic_store_explicit(&alarm_engine, NULL, memory_order_relaxed);
}
