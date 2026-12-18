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
 *
 * The engine pointer here is the only one the port hands to a handler: the
 * alarm's handler stops that engine and smlm_an547_post() posts to it, so
 * no handler keeps a copy, and forgetting this one forgets them all (design
 * section 14, "Quiescence", the fourth sense).  Initialization stores it
 * before any source can be enabled, and smlm_an547_quiesce() clears it only
 * after every source the port knows is disabled at the device and at the
 * NVIC, so a handler that loads it finds either the engine or null, never a
 * stale one.  Reset quiets the same sources before it touches a static.
 */

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "an547.h"

/*
 * The engine the port's handlers serve: set before the alarm's interrupt is
 * enabled and cleared after it is disabled.  A handler that runs without an
 * engine, an alarm armed through an old engine after its quiescence
 * included, reads null and does nothing.  A port's static, because a
 * handler takes no argument.
 */
static smlm_engine_t *_Atomic served;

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
	smlm_engine_t *engine;

	if ((timer->ctl & CTL_FIRED) != CTL_FIRED)
		return;
	timer->ctl = 0;
	engine = atomic_load_explicit(&served, memory_order_acquire);
	if (engine != NULL)
		smlm_request_stop(engine);
	/* The line is low before the return, so the handler is not reentered. */
	__builtin_arm_dsb(0xf);
}

bool
smlm_an547_post(uint32_t queue, const smlm_event_t *event)
{
	smlm_engine_t *engine;
	uint32_t primask;
	bool posted = false;

	/*
	 * Masked, so that no other handler or the thread posts between the
	 * ring's load of its index and its publication: the port serializes
	 * the calls for one queue across priorities (design section 14, "The
	 * queues"), whoever calls.
	 */
	__asm__ volatile ("mrs %0, primask" : "=r"(primask));
	__asm__ volatile ("cpsid i" : : : "memory");
	engine = atomic_load_explicit(&served, memory_order_acquire);
	if (engine != NULL)
		posted = smlm_post_isr(engine, queue, event);
	__asm__ volatile ("msr primask, %0" : : "r"(primask) : "memory");
	return posted;
}

/*
 * The NVIC's words of enable and pending bits that the core implements, 32
 * lines each (ICTR.INTLINESNUM + 1).
 */
static uint32_t
nvic_words(void)
{
	return (*smlm_an547_ictr & SMLM_AN547_ICTR_INTLINESNUM) + 1;
}

/*
 * Whether every interrupt source the port knows is off: each system timer
 * disabled at the device and every NVIC line disabled.  This is what
 * smlm_an547_quiesce() leaves; the port cannot see a source it does not
 * know, such as a transfer still running.
 */
static bool
quiet(void)
{
	for (uint32_t n = 0; n < SMLM_AN547_TIMERS; n++)
		if ((smlm_an547_timer(n)->ctl & SMLM_AN547_TIMER_CTL_ENABLE) != 0)
			return false;
	for (uint32_t w = 0; w < nvic_words(); w++)
		if (smlm_an547_nvic_iser[w] != 0)
			return false;
	return true;
}

/*
 * The one way to an engine, in either time: on a quiet machine with no
 * engine served, the engine on port, stored for the port's handlers, and
 * then, in real time alone, the alarm's interrupt enabled.
 */
static smlm_err
attach(smlm_engine_t **out, const smlm_arena_t arenas[], size_t count,
    const smlm_config_t *cfg, const smlm_port_t *port, bool alarm)
{
	smlm_engine_t *engine;
	smlm_err err;

	if (atomic_load_explicit(&served, memory_order_relaxed) != NULL ||
	    !quiet())
		return SMLM_ERR_PORT;
	err = smlm_init(&engine, arenas, count, cfg, port);
	if (err != SMLM_OK)
		return err;
	atomic_store_explicit(&served, engine, memory_order_release);
	if (alarm) {
		/* The handler runs on this core: the store comes first. */
		atomic_signal_fence(memory_order_seq_cst);
		*smlm_an547_nvic_icpr = 1u << SMLM_AN547_IRQ_ALARM;
		*smlm_an547_nvic_iser = 1u << SMLM_AN547_IRQ_ALARM;
		__builtin_arm_dsb(0xf);
		__builtin_arm_isb(0xf);
	}
	*out = engine;
	return SMLM_OK;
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

	return attach(out, arenas, count, cfg, &port, true);
}

smlm_err
smlm_an547_init_scripted(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	return attach(out, arenas, count, cfg, port, false);
}

/*
 * The port's share of making the arenas quiet (design section 14,
 * "Quiescence"): every system timer, the alarm, the idle's wake and the
 * device left to the firmware, disabled at the device, so none fires again
 * when a line is next enabled; every NVIC line disabled, after which no
 * handler can start on this core; what is pending cleared; and only then
 * the engine forgotten.  A handler that preempted this code has returned
 * before it goes on, so none still holds the engine.  Transfers and
 * sources the port does not know are the firmware's to quiet first.
 */
void
smlm_an547_quiesce(void)
{
	uint32_t words = nvic_words();

	for (uint32_t n = 0; n < SMLM_AN547_TIMERS; n++)
		smlm_an547_timer(n)->ctl = 0;
	for (uint32_t w = 0; w < words; w++)
		smlm_an547_nvic_icer[w] = 0xffffffffu;
	__builtin_arm_dsb(0xf);
	__builtin_arm_isb(0xf);
	for (uint32_t w = 0; w < words; w++)
		smlm_an547_nvic_icpr[w] = 0xffffffffu;
	atomic_signal_fence(memory_order_seq_cst);
	atomic_store_explicit(&served, NULL, memory_order_relaxed);
}
