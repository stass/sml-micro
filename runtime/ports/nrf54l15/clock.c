/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's clock and its one alarm on the nRF54L15's GRTC, the engine
 * pointer the port's handlers use, and the GRTC's part of a quiet machine.
 *
 * The clock is the GRTC's system counter: 52 bits of microseconds, which
 * only a power-on, a brownout, a pin reset or the clear task return to
 * zero.  The port starts it once at boot and never clears or stops it, so
 * the count stays below 2^52 while the device can be powered (142 years)
 * and is the engine's clock zero-extended, with no state of its own.
 *
 * A reading follows the counter's protocol on the Secure register set: the
 * active request, the low half, the high half with its busy and overflow
 * indications, then the request released.  The overflow indication is
 * state of that register set, set when the low half carries after its read
 * and reset by the next read of it, so two readings must never interleave:
 * only the engine thread reads the counter, in now and in the idle, each
 * reading with interrupts masked from the request to its release, and no
 * handler reads it.  grtc.h combines the halves.
 *
 * The alarm is compare channel ALARM.  A write of its low half disables
 * the channel and a write of its high half enables it, and an enabled
 * channel whose value the count has reached or passed raises its event at
 * once, so the alarm writes the low half, clears the event and the
 * pending interrupt while the channel is disabled, and writes the high half
 * last: a replaced value never fires half-written, a firing of the old
 * value is cleared before the new one is enabled, and a passed new time
 * fires at once with no test of the clock here.  A time the counter never
 * reaches disarms by leaving the channel disabled after the low half.
 *
 * The alarm's handler preempts the engine thread anywhere, arming
 * included.  It acts only on the channel's event: it clears the event,
 * which lowers the interrupt, and requests the stop.  An arming it
 * preempts either has not yet cleared the event, and the old value's
 * firing stops one run that then returns at once, or has, and the handler
 * finds nothing.  It writes nothing but the event and the stop flag.
 *
 * The engine pointer here is the only one the port hands to a handler, set
 * before any source is enabled and cleared only after every source the
 * port knows is disabled, so a handler that loads it finds the engine or
 * null, never a stale one.
 */

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "nrf.h"

#include "grtc.h"
#include "nrf54l15.h"
#include "nrf54l15_grtc.h"

/*
 * The engine the port's handlers serve.  A port's static, because a
 * handler takes no argument.
 */
static smlm_engine_t *_Atomic served;

static uint64_t
port_now(void *ctx)
{
	(void)ctx;
	return (smlm_nrf54l15_now());
}

static void
port_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	smlm_nrf54l15_alarm(at);
}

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

uint64_t
smlm_nrf54l15_now(void)
{
	volatile NRF_GRTC_SYSCOUNTER_Type *counter =
	    &NRF_GRTC_S->SYSCOUNTER[GRTC_IRQ_GROUP];
	uint32_t primask = __get_PRIMASK();
	uint64_t count;
	uint32_t low, high;

	__disable_irq();
	counter->ACTIVE = GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Active <<
	    GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Pos;
	do {
		low = counter->SYSCOUNTERL;
		high = counter->SYSCOUNTERH;
	} while (!smlm_nrf54l15_count(low,
	    (high & GRTC_SYSCOUNTER_SYSCOUNTERH_VALUE_Msk) >>
	    GRTC_SYSCOUNTER_SYSCOUNTERH_VALUE_Pos,
	    (high & GRTC_SYSCOUNTER_SYSCOUNTERH_OVERFLOW_Msk) != 0,
	    (high & GRTC_SYSCOUNTER_SYSCOUNTERH_BUSY_Msk) != 0, &count));
	counter->ACTIVE = GRTC_SYSCOUNTER_ACTIVE_ACTIVE_NotActive <<
	    GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Pos;
	__set_PRIMASK(primask);
	return (count);
}

/*
 * Channel's compare event cleared, then its interrupt's pending bit: the
 * read back makes the event's clear complete, so the level it drove is
 * low before the pending bit goes.
 */
void
smlm_nrf54l15_compare_clear(uint32_t channel, IRQn_Type irq)
{
	NRF_GRTC_S->EVENTS_COMPARE[channel] = 0;
	(void)NRF_GRTC_S->EVENTS_COMPARE[channel];
	__DSB();
	NVIC_ClearPendingIRQ(irq);
}

void
smlm_nrf54l15_alarm(uint64_t at)
{
	volatile NRF_GRTC_CC_Type *cc = &NRF_GRTC_S->CC[SMLM_NRF54L15_CC_ALARM];
	smlm_nrf54l15_compare_t compare = smlm_nrf54l15_compare(at,
	    SMLM_NRF54L15_GRTC_LIMIT);

#ifndef SMLM_NRF54L15_SEED_HIGH_FIRST
	cc->CCL = compare.low;
	smlm_nrf54l15_compare_clear(SMLM_NRF54L15_CC_ALARM,
	    SMLM_NRF54L15_IRQ_ALARM);
	if (compare.armed)
		cc->CCH = compare.high;
#else
	if (compare.armed)
		cc->CCH = compare.high;
	cc->CCL = compare.low;
	smlm_nrf54l15_compare_clear(SMLM_NRF54L15_CC_ALARM,
	    SMLM_NRF54L15_IRQ_ALARM);
#endif
	__DSB();
}

void
smlm_nrf54l15_alarm_irq(void)
{
	smlm_engine_t *engine;

	if (NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_ALARM] == 0)
		return;
	NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_ALARM] = 0;
	engine = atomic_load_explicit(&served, memory_order_acquire);
	if (engine != NULL)
		smlm_request_stop(engine);
	/* The event's clear completes before the return. */
	(void)NRF_GRTC_S->EVENTS_COMPARE[SMLM_NRF54L15_CC_ALARM];
	__DSB();
}

bool
smlm_nrf54l15_alarm_pending(void)
{
	return (NVIC_GetPendingIRQ(SMLM_NRF54L15_IRQ_ALARM) != 0);
}

bool
smlm_nrf54l15_post(uint32_t queue, const smlm_event_t *event)
{
	uint32_t primask = __get_PRIMASK();
	smlm_engine_t *engine;
	bool posted = false;

	/*
	 * Masked, so that no other handler or the thread posts between the
	 * ring's load of its index and its publication.
	 */
	__disable_irq();
	engine = atomic_load_explicit(&served, memory_order_acquire);
	if (engine != NULL)
		posted = smlm_post_isr(engine, queue, event);
	__set_PRIMASK(primask);
	return (posted);
}

/* The NVIC's words of enable and pending bits the device has. */
enum {
	NVIC_WORDS = (GPIOTE30_1_IRQn + 1 + 31) / 32,
};

bool
smlm_nrf54l15_grtc_quiet(void)
{
	for (size_t n = 0; n < SMLM_NRF54L15_GRTC_CHANNELS; n++)
		if (NRF_GRTC_S->CC[n].CCEN != 0 ||
		    NRF_GRTC_S->EVENTS_COMPARE[n] != 0)
			return (false);
	return (NRF_GRTC_S->INTEN0 == 0 && NRF_GRTC_S->INTEN1 == 0 &&
	    NRF_GRTC_S->INTEN2 == 0 && NRF_GRTC_S->INTEN3 == 0);
}

bool
smlm_nrf54l15_lines_quiet(void)
{
	for (size_t w = 0; w < NVIC_WORDS; w++)
		if (NVIC->ISER[w] != 0 || NVIC->ISPR[w] != 0)
			return (false);
	return (true);
}

void
smlm_nrf54l15_grtc_quiesce(void)
{
	for (size_t n = 0; n < SMLM_NRF54L15_GRTC_CHANNELS; n++)
		NRF_GRTC_S->CC[n].CCEN = GRTC_CC_CCEN_ACTIVE_Disable <<
		    GRTC_CC_CCEN_ACTIVE_Pos;
	NRF_GRTC_S->INTENCLR0 = 0xffffffffu;
	NRF_GRTC_S->INTENCLR1 = 0xffffffffu;
	NRF_GRTC_S->INTENCLR2 = 0xffffffffu;
	NRF_GRTC_S->INTENCLR3 = 0xffffffffu;
	for (size_t n = 0; n < SMLM_NRF54L15_GRTC_CHANNELS; n++)
		NRF_GRTC_S->EVENTS_COMPARE[n] = 0;
	(void)NRF_GRTC_S->INTEN3;
	__DSB();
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
	    !smlm_nrf54l15_grtc_quiet() || !smlm_nrf54l15_lines_quiet())
		return (SMLM_ERR_PORT);
	err = smlm_init(&engine, arenas, count, cfg, port);
	if (err != SMLM_OK)
		return (err);
	atomic_store_explicit(&served, engine, memory_order_release);
	if (alarm) {
		/* The handler runs on this core: the store comes first. */
		atomic_signal_fence(memory_order_seq_cst);
		NRF_GRTC_S->SMLM_NRF54L15_INTENSET_ALARM =
		    1u << SMLM_NRF54L15_CC_ALARM;
		NVIC_ClearPendingIRQ(SMLM_NRF54L15_IRQ_ALARM);
		NVIC_EnableIRQ(SMLM_NRF54L15_IRQ_ALARM);
		__DSB();
		__ISB();
	}
	*out = engine;
	return (SMLM_OK);
}

smlm_err
smlm_nrf54l15_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg)
{
	static const smlm_port_t port = {
		.now = port_now,
		.alarm = port_alarm,
		.tick_hz = SMLM_NRF54L15_TICK_HZ,
	};

	return (attach(out, arenas, count, cfg, &port, true));
}

smlm_err
smlm_nrf54l15_init_scripted(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	return (attach(out, arenas, count, cfg, port, false));
}

/*
 * The port's share of making the arenas quiet: every GRTC channel and its
 * interrupts disabled at the device with its events cleared, so none fires
 * when a line is next enabled; every NVIC line disabled, after which no
 * handler can start on this core; what is pending cleared; and only then
 * the engine forgotten.  The counter keeps counting.  Transfers and
 * sources the port does not know are the firmware's to quiet first.
 */
void
smlm_nrf54l15_quiesce(void)
{
	smlm_nrf54l15_grtc_quiesce();
	for (size_t w = 0; w < NVIC_WORDS; w++)
		NVIC->ICER[w] = 0xffffffffu;
	__DSB();
	__ISB();
	for (size_t w = 0; w < NVIC_WORDS; w++)
		NVIC->ICPR[w] = 0xffffffffu;
	atomic_signal_fence(memory_order_seq_cst);
	atomic_store_explicit(&served, NULL, memory_order_relaxed);
}

/*
 * The test firmware's device: channel DEVICE raising its event at at, its
 * interrupt on a line of its own below the alarm's priority.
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
