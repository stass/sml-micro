/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's measurement firmware, one case per build
 * (SMLM_NRF54L15_CASE_<name>), each run after the runner's start line inside
 * its result block.  Cycle counts are taken with one load of the cycle
 * counter at each end, inside a window checked against the GRTC
 * (measure.h); a refused window ends the run as failed.  Times across a
 * sleep are GRTC ticks of a microsecond, with no window and no cycles.
 *
 *   costs     windows of a wait alone, from 1 ms to 50 ms: the
 *             cross-check;
 *             the cost of a timestamp and of one reading of the engine's
 *             clock; a GRTC compare to its handler's first statement; the
 *             idle's return after its wake time, and after a device's
 *             interrupt; one EasyDMA transmit, and one receive of the
 *             runner's bytes, asked for by the line "measure send"; and how
 *             far the main stack grows over an engine with nothing loaded.
 *             Built with SMLM_MEASURE_SEED_COUNTER_PAUSED, the cycle
 *             counter is off for part of a window;
 *   dispatch  the interpreter over a hand-assembled loop of three steps,
 *             its bytecode in RRAM, read through the cache, and in RAM,
 *             with fuel charged at every step and by block, the
 *             interpreter's own code always in RRAM; and how far the main
 *             stack grows over admission and over the interpreter's call;
 *             built once for each dispatch strategy;
 *   programs  the interpreter over compiled programs (measure_programs.h),
 *             their images and the interpreter in RRAM, heap and stack in
 *             RAM; built once for each strategy, and only when a
 *             measurement asks for it.
 *
 * A status per failure: 3, a window refused; 4, a quantity that cannot be
 * (an interrupt before its compare, an idle that returned early, a receive
 * that failed, a program with another result); 5, no stack mark.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "measure.h"
#include "nrf54l15.h"
#include "smlmicro.h"
#if defined(SMLM_NRF54L15_CASE_costs)
#include "test_device.h"
#elif defined(SMLM_NRF54L15_CASE_dispatch)
#include "measure_loop.h"
#elif defined(SMLM_NRF54L15_CASE_programs)
#include "measure_programs.h"
#endif

void
smlm_measure_write(const char *text)
{
	(void)smlm_nrf54l15_write_out(text);
}

void
smlm_measure_give_up(uint32_t status, const char *what)
{
	smlm_measure_write(what);
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, status);
}

/*
 * Waits for the GRTC's next edge, interrupts masked, by reading the count's
 * low half alone, so the edge is known more closely than one reading of
 * the engine's clock could tell.
 */
smlm_measure_edge_t
smlm_measure_edge(void)
{
	volatile NRF_GRTC_SYSCOUNTER_Type *counter =
	    &NRF_GRTC_S->SYSCOUNTER[GRTC_IRQ_GROUP];
	uint32_t primask = __get_PRIMASK();
	uint32_t old, low, earlier, last, cycles;
	uint64_t before;

	/*
	 * The mask holds the count's one reader to this loop, and the active
	 * request, made after the engine's clock found the count valid, keeps
	 * it valid.
	 */
	__disable_irq();
	before = smlm_nrf54l15_now();
	counter->ACTIVE = GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Active <<
	    GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Pos;
	last = smlm_measure_cycles();
	old = counter->SYSCOUNTERL;
	cycles = smlm_measure_cycles();
	do {
		earlier = last;
		last = cycles;
		low = counter->SYSCOUNTERL;
		cycles = smlm_measure_cycles();
	} while (low == old);
	counter->ACTIVE = GRTC_SYSCOUNTER_ACTIVE_ACTIVE_NotActive <<
	    GRTC_SYSCOUNTER_ACTIVE_ACTIVE_Pos;
	__set_PRIMASK(primask);
	/*
	 * The reading before the last began after earlier and gave the old
	 * count, so the edge came after earlier.
	 */
	return ((smlm_measure_edge_t){
		.ticks = before + (low - (uint32_t)before),
		.cycles = cycles,
		.late = cycles - earlier,
	});
}

#if defined(SMLM_NRF54L15_CASE_costs)

enum {
	MS = SMLM_NRF54L15_TICK_HZ / 1000,
	WAKES = 100,
	/* From arming a compare to its time: many readings of the clock. */
	LEAD = 200,
	TRANSMIT_BYTES = 60,
	RECEIVE_BYTES = 16,
	/* The runner's bytes come a fraction of a second after the line. */
	RECEIVE_WAIT = 2 * SMLM_NRF54L15_TICK_HZ,
};

/* The device handler's first cycle count, and whether it has run. */
static volatile uint32_t handler_cycles;
static volatile bool handled;

void
smlm_nrf54l15_device_irq(void)
{
	uint32_t entered = smlm_measure_cycles();

	if (!smlm_nrf54l15_device_fired())
		return;
	handler_cycles = entered;
	handled = true;
	smlm_nrf54l15_doorbell_ring();
}

/*
 * From a GRTC compare's time to the handler's first statement, the thread
 * spinning.  The compare's time in cycles is counted on from the earliest
 * an edge of the same count can have been, which makes a sample long by up
 * to the figure `edge_late`.  Whether the count the core reads and the count
 * the compare sees change at the same moment is not known, so a sample is
 * uncertain by a tick, 128 cycles.
 */
static void
measure_interrupt(void)
{
	smlm_measure_figure_t entry = { 0 }, late = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();

	for (int i = 0; i < WAKES; i++) {
		smlm_measure_edge_t edge = smlm_measure_edge();
		uint32_t due = edge.cycles - edge.late +
		    LEAD * SMLM_MEASURE_CYCLES_PER_TICK;

		handled = false;
		smlm_nrf54l15_device_at(edge.ticks + LEAD);
		while (!handled)
			;
		if ((int32_t)(handler_cycles - due) < 0)
			smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
			    "an interrupt came before its compare");
		smlm_measure_sample(&entry, handler_cycles - due);
		smlm_measure_sample(&late, edge.late);
	}
	smlm_nrf54l15_device_off();
	smlm_measure_window_close("interrupt", open);
	smlm_measure_write_figure("compare_to_handler", "cycles", 1,
	    &entry);
	smlm_measure_write_figure("edge_late", "cycles", 1, &late);
}

/*
 * The core asleep in the idle until its wake time, and until a device's
 * interrupt: from that time to the idle's return, in GRTC ticks, the
 * reading of the clock after it included.
 */
static void
measure_idle(void)
{
	static const char ticks_unit[] = "ticks";
	smlm_measure_figure_t wake = { 0 }, device = { 0 };

	for (int i = 0; i < 2 * WAKES; i++) {
		bool by_device = i >= WAKES;
		uint64_t due = smlm_nrf54l15_now() + LEAD, seen;

		smlm_nrf54l15_doorbell_clear();
		handled = false;
		if (by_device)
			smlm_nrf54l15_device_at(due);
		smlm_nrf54l15_idle_until(by_device ? SMLM_NEVER : due);
		seen = smlm_nrf54l15_now();
		if (seen < due || handled != by_device)
			smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
			    "the idle returned early");
		smlm_measure_sample(by_device ? &device : &wake,
		    (uint32_t)(seen - due));
	}
	smlm_nrf54l15_device_off();
	smlm_measure_write_figure("idle_wake", ticks_unit, 1, &wake);
	smlm_measure_write_figure("idle_device_wake", ticks_unit, 1, &device);
}

/*
 * One transfer of the port's writer: TRANSMIT_BYTES copied to its buffer
 * and added to the block's checksum, sent by EasyDMA, and waited for.  The
 * bytes are a line of the block without its end, which is sent after.
 */
static void
measure_transmit(void)
{
	static const char bytes[TRANSMIT_BYTES + 1] =
	    "out measured 0123456789abcdef0123456789abcdef0123456789abcde";
	smlm_measure_figure_t transmit = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();
	uint32_t start = smlm_measure_cycles();
	bool sent = smlm_nrf54l15_write(bytes, TRANSMIT_BYTES);

	smlm_measure_sample(&transmit, smlm_measure_cycles() - start);
	(void)smlm_nrf54l15_write("\n", 1);
	if (!sent)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the transmit failed");
	smlm_measure_window_close("transmit", open);
	smlm_measure_write_figure("transmit", "cycles", TRANSMIT_BYTES,
	    &transmit);
}

/*
 * One receive by EasyDMA of the runner's bytes: the cost of arming it, and
 * the time from the first byte's arrival to the transfer's end, which the
 * line's rate sets, over the bytes after the first.  Each end is seen by a
 * loop that reads the clock, so the time is uncertain by about one figure
 * `now`.  The second window opens once the bytes are asked for, before any
 * can have come.
 */
static void
measure_receive(void)
{
	static const char expected[RECEIVE_BYTES + 1] = "0123456789abcdef";
	static uint8_t buffer[RECEIVE_BYTES];
	smlm_measure_figure_t arm = { 0 }, receive = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();
	uint32_t start, first;
	uint64_t until;
	bool armed;

	NRF_UARTE20_S->EVENTS_RXDRDY = 0;
	start = smlm_measure_cycles();
	armed = smlm_nrf54l15_receive_arm(buffer, sizeof(buffer));
	smlm_measure_sample(&arm, smlm_measure_cycles() - start);
	if (!armed)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the receive was refused");
	smlm_measure_window_close("receive_arm", open);
	smlm_measure_write_figure("receive_arm", "cycles", 1, &arm);
	(void)smlm_nrf54l15_write_out("measure send");
	open = smlm_measure_edge();
	if (NRF_UARTE20_S->EVENTS_RXDRDY != 0)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "bytes came before the window");
	until = open.ticks + RECEIVE_WAIT;
	while (NRF_UARTE20_S->EVENTS_RXDRDY == 0 && smlm_nrf54l15_now() < until)
		;
	first = smlm_measure_cycles();
	while (!smlm_nrf54l15_receive_done() && smlm_nrf54l15_now() < until)
		;
	smlm_measure_sample(&receive, smlm_measure_cycles() - first);
	if (!smlm_nrf54l15_receive_done())
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the runner's bytes never came");
	smlm_nrf54l15_receive_stop();
	for (size_t i = 0; i < sizeof(buffer); i++)
		if (buffer[i] != (uint8_t)expected[i])
			smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
			    "other bytes came");
	smlm_measure_window_close("receive", open);
	smlm_measure_write_figure("receive", "cycles", RECEIVE_BYTES - 1,
	    &receive);
}

/*
 * How far the main stack grows over an engine with nothing loaded: its
 * start, runs across WAKES firings of the alarm, a sleep ended by the
 * device's handler, and its quiescence.  The alarm is armed once for each
 * firing, so its handler preempts the runs wherever it falls: a firing
 * before a run's poll stops that run, and one after the poll stops none.
 * The figure is the deepest growth met, not the deepest there can be.
 */
static void
measure_engine_stack(void)
{
	const smlm_config_t config = { .apps = 1 };
	smlm_nrf54l15_arenas_t place = smlm_nrf54l15_arenas();
	const smlm_arena_t arenas[] = {
		{ place.normal, place.normal_bytes, SMLM_MEMORY_NORMAL },
	};
	smlm_measure_figure_t figure = { 0 };
	smlm_engine_t *engine = NULL;
	uint32_t stops = 0;

	smlm_measure_stack_paint();
	if (smlm_nrf54l15_init(&engine, arenas, 1, &config) != SMLM_OK)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE, "no engine");
	for (int i = 0; i < WAKES; i++) {
		uint64_t due = smlm_nrf54l15_now() + LEAD;

		smlm_nrf54l15_alarm(due);
		while (smlm_nrf54l15_now() < due + LEAD)
			if (smlm_run(engine, 0, SMLM_NEVER).reason ==
			    SMLM_RUN_STOP)
				stops++;
	}
	if (stops == 0)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the alarm stopped no run");
	smlm_nrf54l15_alarm(SMLM_NEVER);
	smlm_nrf54l15_doorbell_clear();
	smlm_nrf54l15_device_at(smlm_nrf54l15_now() + LEAD);
	smlm_nrf54l15_idle_until(SMLM_NEVER);
	smlm_nrf54l15_device_off();
	smlm_nrf54l15_quiesce();
	smlm_measure_sample_mark(&figure);
	smlm_measure_write_figure("stack_engine", "bytes", 1, &figure);
}

static void
run_case(void)
{
	smlm_measure_wait("wait_1ms", MS);
	smlm_measure_wait("wait_10ms", 10 * MS);
	smlm_measure_wait("wait_50ms", 50 * MS);
	smlm_measure_readings();
	measure_interrupt();
	measure_idle();
	measure_transmit();
	measure_receive();
	smlm_measure_check_mark();
	measure_engine_stack();
}

#elif defined(SMLM_NRF54L15_CASE_dispatch)

static void
run_case(void)
{
	const uint8_t *rram = smlm_measure_loop_code();
	static uint8_t ram[SMLM_MEASURE_LOOP_BYTES];

	for (size_t i = 0; i < sizeof(ram); i++)
		ram[i] = rram[i];
	smlm_measure_check_mark();
	smlm_measure_loop("step_charged_rram", rram, false);
	smlm_measure_loop("block_charged_rram", rram, true);
	smlm_measure_loop("step_charged_ram", ram, false);
	smlm_measure_loop("block_charged_ram", ram, true);
	smlm_measure_loop_stacks();
}

#elif defined(SMLM_NRF54L15_CASE_programs)

/*
 * The events are the RRAM cache's own, of instructions and constants alike:
 * the core counts none over a run.  Both count together, from the check
 * before the first timed run on; counted is the one asked for.
 */
static const struct {
	const char			*name;
	const volatile uint32_t		*count;
} events[] = {
	{ "cache_hits", &NRF_ICACHE->PROFILING.HIT },
	{ "cache_misses", &NRF_ICACHE->PROFILING.MISS },
};

static size_t counted;

const char *
smlm_measure_event_name(size_t event)
{
	return (event < sizeof(events) / sizeof(events[0]) ?
	    events[event].name : NULL);
}

void
smlm_measure_event_start(size_t event)
{
	counted = event;
	NRF_ICACHE->PROFILING.ENABLE =
	    CACHE_PROFILING_ENABLE_ENABLE_Enable <<
	    CACHE_PROFILING_ENABLE_ENABLE_Pos;
	NRF_ICACHE->PROFILING.CLEAR = CACHE_PROFILING_CLEAR_CLEAR_Clear <<
	    CACHE_PROFILING_CLEAR_CLEAR_Pos;
	__DSB();
	__ISB();
}

uint32_t
smlm_measure_event_stop(void)
{
	__DSB();
	return (*events[counted].count);
}

/* That code read from RRAM hits in the cache, and that a start clears. */
static void
check_counters(void)
{
	uint32_t hits;

	smlm_measure_event_start(0);
	for (int i = 0; i < 10000; i++)
		__NOP();
	hits = smlm_measure_event_stop();
	smlm_measure_event_start(0);
	if (hits == 0 || smlm_measure_event_stop() >= hits / 2)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the cache's counters do not count from zero");
}

static void
run_case(void)
{
	check_counters();
	smlm_measure_run_programs();
}

#else
#error "no SMLM_NRF54L15_CASE_ for this build"
#endif

void
smlm_nrf54l15_main(void)
{
	smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);
	smlm_measure_cycles_start();
	run_case();
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
}
