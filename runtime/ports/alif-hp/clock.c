/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's clock and its one alarm, and the host loop's doorbell and
 * idle, on the timer (timer.h) that the universal timer's channel drives.
 *
 * The timer's one deadline has one owner at a time.  Inside a run it is the
 * engine's alarm, and taking it requests the run's stop.  The engine
 * disarms before a run returns, so outside a run the idle sets it to its
 * wake time, and taking it does nothing more, since the compare's interrupt
 * has already ended the sleep.  Handing it over needs no step: whatever
 * event the last owner's compare left brings a settling of the new
 * deadline.
 *
 * What is kept here is read and changed only with interrupts masked or in
 * the compare's handler.  Only the engine thread calls the functions, so
 * no other handler forms the time.
 */

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "timer.h"

/* A port's statics, because a handler takes no argument. */
static struct {
	smlm_alif_hp_timer_t	timer;
	smlm_engine_t		*served;	/* null before its init */
	bool			stops;	/* the deadline is the engine's */
} clock;

/* Rung by handlers, cleared by the host loop. */
static _Atomic uint32_t doorbell;

/* Interrupts masked, with the mask to restore. */
static uint32_t
enter(void)
{
	uint32_t primask = __get_PRIMASK();

	__disable_irq();
	return (primask);
}

static void
leave(uint32_t primask)
{
	__set_PRIMASK(primask);
}

/* Settles the timer and does what a deadline taken asks. */
static void
settle(void)
{
	if (smlm_alif_hp_timer_settle(&clock.timer) && clock.stops &&
	    clock.served != NULL)
		smlm_request_stop(clock.served);
}

static void
set_deadline(uint64_t at, bool stops)
{
	clock.timer.deadline = at;
	clock.stops = stops;
	settle();
#ifdef SMLM_ALIF_HP_SEED_DEADLINE_ONLY
	if (at == SMLM_NEVER)
		NVIC_DisableIRQ(SMLM_ALIF_HP_IRQ_TIMER);
#endif
}

void
smlm_alif_hp_timer_irq(void)
{
	settle();
}

void
smlm_alif_hp_clock_start(uint64_t time)
{
	uint32_t primask = enter();

	NVIC_DisableIRQ(SMLM_ALIF_HP_IRQ_TIMER);
	smlm_alif_hp_channel_start((uint32_t)time);
	clock.timer.time = time;
	set_deadline(SMLM_NEVER, false);
	/* What an earlier start left pending; the event itself is clear. */
	NVIC_ClearPendingIRQ(SMLM_ALIF_HP_IRQ_TIMER);
	NVIC_EnableIRQ(SMLM_ALIF_HP_IRQ_TIMER);
	leave(primask);
}

uint64_t
smlm_alif_hp_now(void)
{
	uint32_t primask = enter();
	uint64_t time = smlm_alif_hp_timer_now(&clock.timer);

	leave(primask);
	return (time);
}

void
smlm_alif_hp_alarm(uint64_t at)
{
	uint32_t primask = enter();

	set_deadline(at, true);
	leave(primask);
}

static uint64_t
port_now(void *ctx)
{
	(void)ctx;
	return (smlm_alif_hp_now());
}

static void
port_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	smlm_alif_hp_alarm(at);
}

smlm_err
smlm_alif_hp_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg)
{
	static const smlm_port_t port = {
		.now = port_now,
		.alarm = port_alarm,
		.tick_hz = SMLM_ALIF_HP_TICK_HZ,
	};
	smlm_engine_t *engine;
	uint32_t primask;
	smlm_err err;

	if (clock.served != NULL)
		return (SMLM_ERR_PORT);
	err = smlm_init(&engine, arenas, count, cfg, &port);
	if (err != SMLM_OK)
		return (err);
	primask = enter();
	clock.served = engine;
	leave(primask);
	*out = engine;
	return (SMLM_OK);
}

void
smlm_alif_hp_doorbell_ring(void)
{
	atomic_store_explicit(&doorbell, 1, memory_order_release);
}

void
smlm_alif_hp_doorbell_clear(void)
{
	(void)atomic_exchange_explicit(&doorbell, 0, memory_order_acquire);
}

/*
 * The tests run with interrupts masked, so an interrupt that comes after
 * them is still pending at the WFI, and a pending interrupt that would
 * preempt an unmasked core ends WFI at once.  Its handler runs in the
 * window where the loop unmasks, and then the tests are made again.
 */
void
smlm_alif_hp_idle_until(uint64_t wake)
{
	__disable_irq();
#ifndef SMLM_ALIF_HP_SEED_IDLE_NO_DEADLINE
	set_deadline(wake, false);
#endif
	while (atomic_load_explicit(&doorbell, memory_order_acquire) == 0 &&
	    smlm_alif_hp_timer_now(&clock.timer) < wake) {
		__DSB();
		__WFI();
		__enable_irq();
		__ISB();
		__disable_irq();
	}
	set_deadline(SMLM_NEVER, false);
	__enable_irq();
	__ISB();
}
