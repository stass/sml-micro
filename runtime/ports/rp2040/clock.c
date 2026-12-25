/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's clock and its one alarm on the RP2040's timer, the engine
 * pointer the port's handlers use, and the port's part of a quiet machine.
 *
 * The clock is the 64-bit microsecond counter, zero at reset, read from its
 * raw halves, which any context may read.
 *
 * An alarm compares the counter's low half for equality.  A match armed for
 * a time that passed meanwhile would wait for a lap of that half, about 72
 * minutes, so arming reads the counter afterwards and pends the alarm's
 * interrupt itself when the time has come: the handler is the one place
 * that acts.  A time more than a lap ahead matches at each lap before it, so
 * the handler acts only when the whole count has reached the time, and else
 * arms the alarm again.  A second interrupt for one time is harmless.
 *
 * The time the handler compares with is written with interrupts masked, with
 * the alarm it belongs to, so the handler never finds half of it.
 *
 * The engine pointer is the only one the port hands to a handler, set
 * before the alarm's line is enabled and cleared only after every line but
 * the console's and the color LEDs' is disabled, so a handler that loads it
 * finds the engine or null, never a stale one.  The handlers of those lines
 * never touch an engine or its arena, and the lines stay on.
 */

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "hardware/structs/io_bank0.h"
#include "hardware/structs/nvic.h"
#include "hardware/structs/pwm.h"
#include "hardware/structs/timer.h"
#include "hardware/sync.h"

#include "rp2040.h"
#include "timer.h"

/* The one line that quiescence leaves on. */
#define CONSOLE_LINE	(1u << USBCTRL_IRQ)

/* The ends of the color LEDs' frames. */
#define GENERATOR_LINES	(1u << PIO0_IRQ_0 | 1u << PIO0_IRQ_1)

/* The alarms' lines, the first of the NVIC's word. */
#define ALARM_LINES	((1u << SMLM_RP2040_ALARMS) - 1u)

/* The linker script's symbols. */
extern uint8_t smlm_rp2040_arena_start[];
extern uint8_t smlm_rp2040_arena_end[];

/* The engine the port's handlers serve: a port's static. */
static smlm_engine_t *_Atomic served;

/* The time the engine's alarm is set to. */
static uint64_t alarm_at;

void
smlm_rp2040_alarm_off(uint32_t alarm)
{
	timer_hw->armed = 1u << alarm;
	timer_hw->intr = 1u << alarm;
	/* The read back lowers the line before its pending bit goes. */
	(void)timer_hw->intr;
	__dsb();
	nvic_hw->icpr = SMLM_RP2040_ALARM_LINE(alarm);
}

void
smlm_rp2040_alarm_arm(uint32_t alarm, uint64_t at)
{
	smlm_rp2040_alarm_off(alarm);
	timer_hw->alarm[alarm] = (uint32_t)at;
#ifndef SMLM_RP2040_SEED_PASSED_UNSEEN
	if (smlm_rp2040_now_us() >= at)
		nvic_hw->ispr = SMLM_RP2040_ALARM_LINE(alarm);
#endif
}

bool
smlm_rp2040_alarm_reached(uint32_t alarm, uint64_t at)
{
	timer_hw->intr = 1u << alarm;
	(void)timer_hw->intr;
#ifndef SMLM_RP2040_SEED_LAP_UNSEEN
	if (smlm_rp2040_now_us() < at) {
		smlm_rp2040_alarm_arm(alarm, at);
		return (false);
	}
#else
	(void)at;
#endif
	return (true);
}

#ifdef SMLM_RP2040_SEED_ENGINE_HANG
/* The engines attached so far. */
static uint32_t engines;
#endif

static uint64_t
port_now([[maybe_unused]] void *ctx)
{
#ifdef SMLM_RP2040_SEED_ENGINE_HANG
	/* The seed: the second engine never returns from its first run. */
	if (engines == 2)
		for (;;)
			;
#endif
	return (smlm_rp2040_now_us());
}

static void
port_alarm([[maybe_unused]] void *ctx, uint64_t at)
{
	smlm_rp2040_alarm(at);
}

void
smlm_rp2040_alarm(uint64_t at)
{
	uint32_t mask = save_and_disable_interrupts();

	alarm_at = at;
	smlm_rp2040_alarm_arm(SMLM_RP2040_ALARM_ENGINE, at);
	restore_interrupts(mask);
}

void
smlm_rp2040_alarm_irq(void)
{
	smlm_engine_t *engine;

	if (!smlm_rp2040_alarm_reached(SMLM_RP2040_ALARM_ENGINE, alarm_at))
		return;
	engine = atomic_load_explicit(&served, memory_order_acquire);
	if (engine != NULL)
		smlm_request_stop(engine);
}

bool
smlm_rp2040_post(uint32_t queue, const smlm_event_t *event)
{
	/*
	 * Masked, so that no other handler or the thread posts between the
	 * ring's load of its index and its publication.
	 */
	uint32_t mask = save_and_disable_interrupts();
	smlm_engine_t *engine = atomic_load_explicit(&served,
	    memory_order_acquire);
	bool posted = engine != NULL && smlm_post_isr(engine, queue, event);

	restore_interrupts(mask);
	return (posted);
}

/*
 * A line that is off interrupts nothing, whatever its device holds pending:
 * the boot ROM leaves some so.  The alarms' lines the port turns on, so
 * nothing may wait there.
 */
bool
smlm_rp2040_quiet(void)
{
	return (timer_hw->armed == 0 && timer_hw->inte == 0 &&
	    timer_hw->intr == 0 && (nvic_hw->iser & ~CONSOLE_LINE) == 0 &&
	    (nvic_hw->ispr & ALARM_LINES) == 0);
}

smlm_arena_t
smlm_rp2040_arena(void)
{
	return ((smlm_arena_t){ .base = smlm_rp2040_arena_start,
	    .bytes = (size_t)(smlm_rp2040_arena_end - smlm_rp2040_arena_start),
	    .memory_class = SMLM_MEMORY_NORMAL });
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
	    !smlm_rp2040_quiet())
		return (SMLM_ERR_PORT);
	err = smlm_init(&engine, arenas, count, cfg, port);
	if (err != SMLM_OK)
		return (err);
	atomic_store_explicit(&served, engine, memory_order_release);
#ifdef SMLM_RP2040_SEED_ENGINE_HANG
	engines++;
#endif
	if (alarm) {
		timer_hw->inte = 1u << SMLM_RP2040_ALARM_ENGINE;
		nvic_hw->iser = SMLM_RP2040_ALARM_LINE(SMLM_RP2040_ALARM_ENGINE);
	}
	*out = engine;
	return (SMLM_OK);
}

smlm_err
smlm_rp2040_init(smlm_engine_t **out, const smlm_config_t *cfg)
{
	static const smlm_port_t port = {
		.now = port_now,
		.alarm = port_alarm,
		.tick_hz = SMLM_RP2040_TICK_HZ,
	};

	const smlm_arena_t arena = smlm_rp2040_arena();

	return (attach(out, &arena, 1, cfg, &port, true));
}

smlm_err
smlm_rp2040_init_scripted(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port)
{
	return (attach(out, arenas, count, cfg, port, false));
}

/*
 * Every line but the console's and those of the color LEDs' generators, which
 * reach no engine, disabled, after which no handler that could reach the
 * engine starts; the timer's alarms and interrupts off and cleared, no load of a
 * PWM slice due and no level of an input asked for; and only then the engine
 * forgotten.  The counter keeps counting.
 */
void
smlm_rp2040_quiesce(void)
{
	nvic_hw->icer = ~(CONSOLE_LINE | GENERATOR_LINES);
	__dsb();
	__isb();
	timer_hw->inte = 0;
	pwm_hw->inte = 0;
	for (uint32_t i = 0; i < SMLM_RP2040_INPUT_REGISTERS; i++)
		io_bank0_hw->proc0_irq_ctrl.inte[i] = 0;
	for (uint32_t alarm = 0; alarm < SMLM_RP2040_ALARMS; alarm++)
		smlm_rp2040_alarm_off(alarm);
	atomic_store_explicit(&served, NULL, memory_order_relaxed);
}
