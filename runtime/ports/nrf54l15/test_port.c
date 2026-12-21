/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test firmware of the nRF54L15 port's time and host loop, one case
 * per build (SMLM_NRF54L15_CASE_<name>), each run after the runner's start
 * line inside its result block, over an engine with nothing loaded:
 *
 *   clock  the clock (clock.c) and its alarm: readings never decrease
 *          while the alarm's interrupts fire; a passed time stops the
 *          first poll; a replaced value that fired, its interrupt still
 *          pending, stops nothing before the new time; no stop comes
 *          early; a time at or above 2^52, a distant time whose low 52
 *          bits have passed, and SMLM_NEVER never fire; a firing between
 *          runs costs one run; the port holds one engine;
 *   loop   the doorbell and the idle (idle.c), and a host loop built from
 *          them, with the GRTC's device channel playing a device;
 *   post   posting from the device's handler through the port;
 *   quiet  quiescence at a re-entry of the reset path: a first life leaves
 *          the device's compare pending, a receive and a transmit
 *          running, and enters the reset path again; the second life
 *          finds every source quiet and ends the block the first opened.
 *
 * The test plays the engine where it must: it arms the alarm before every
 * poll, as smlm_run arms before every hand-out of fuel, since every return
 * of a run consumes the stop flag.  A firing that has not come by
 * NEVER_BOUND after its time is taken never to come.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "nrf54l15.h"
#include "smlmicro.h"
#if !defined(SMLM_NRF54L15_CASE_clock)
#include "test_device.h"
#endif
#if defined(SMLM_NRF54L15_CASE_post)
#include "engine.h"
#include "ring.h"
#endif
#if defined(SMLM_NRF54L15_CASE_quiet)
#include "nrf.h"
#include "nrf54l15_grtc.h"
#endif

enum {
	MS = SMLM_NRF54L15_TICK_HZ / 1000,
	NEVER_BOUND = 100 * MS,
	RECORDS = 4,
	KIND = 0x5e,
	EVENTS = 3,
};

/* Writes "name: what value" as the test's own line; returns false. */
static bool
test_fail(const char *name, const char *what, uint32_t value)
{
	static const char digits[] = "0123456789abcdef";
	char text[96];
	size_t at = 0;

	for (const char *c = name; *c != '\0' && at < 40; c++)
		text[at++] = *c;
	text[at++] = ':';
	text[at++] = ' ';
	for (const char *c = what; *c != '\0' && at < 84; c++)
		text[at++] = *c;
	text[at++] = ' ';
	for (int shift = 28; shift >= 0; shift -= 4)
		text[at++] = digits[(value >> shift) & 0xfu];
	text[at] = '\0';
	(void)smlm_nrf54l15_write_out(text);
	return (false);
}

/* Writes "name ok" for a check that passed; returns ok. */
static bool
test_report(const char *name, bool ok)
{
	char text[64];
	size_t at = 0;

	if (!ok)
		return (false);
	for (const char *c = name; *c != '\0' && at < 56; c++)
		text[at++] = *c;
	text[at++] = ' ';
	text[at++] = 'o';
	text[at++] = 'k';
	text[at] = '\0';
	(void)smlm_nrf54l15_write_out(text);
	return (true);
}

/* An engine of config in the port's normal arena, through the port. */
static smlm_engine_t *
test_engine(const smlm_config_t *config)
{
	smlm_nrf54l15_arenas_t place = smlm_nrf54l15_arenas();
	const smlm_arena_t arenas[] = {
		{ place.normal, place.normal_bytes, SMLM_MEMORY_NORMAL },
	};
	smlm_engine_t *engine = NULL;
	smlm_err err;

	err = smlm_nrf54l15_init(&engine, arenas, 1, config);
	if (err != SMLM_OK) {
		(void)test_fail("engine", "smlm_nrf54l15_init", (uint32_t)err);
		return (NULL);
	}
	return (engine);
}

static smlm_engine_t *engine;

[[maybe_unused]] static void
mask(void)
{
	__asm__ volatile ("cpsid i" : : : "memory");
}

[[maybe_unused]] static void
unmask(void)
{
	__asm__ volatile ("cpsie i" : : : "memory");
	__asm__ volatile ("isb" : : : "memory");
}

#if defined(SMLM_NRF54L15_CASE_clock)

static bool
poll_stop(void)
{
	return (smlm_run(engine, 0, SMLM_NEVER).reason == SMLM_RUN_STOP);
}

/*
 * Disarms, then consumes with one poll a stop the last time armed may have
 * requested between the caller's last poll and the disarm, so the next
 * test starts with no stop pending.
 */
static void
disarm(void)
{
	smlm_nrf54l15_alarm(SMLM_NEVER);
	(void)poll_stop();
}

/*
 * Polls, arming at before each, until a stop or until NEVER_BOUND past
 * at; reports whether a stop came, and when the clock was read after it.
 * For a time within NEVER_BOUND of SMLM_NEVER the runner's deadline is the
 * bound.
 */
static bool
wait_stop(uint64_t at, uint64_t *seen)
{
	uint64_t deadline = at < SMLM_NEVER - NEVER_BOUND ? at + NEVER_BOUND :
	    SMLM_NEVER;

	for (;;) {
		bool stopped;

		smlm_nrf54l15_alarm(at);
		stopped = poll_stop();
		*seen = smlm_nrf54l15_now();
		if (stopped)
			return (true);
		if (*seen >= deadline)
			return (false);
	}
}

/*
 * For 200 ms the alarm fires every half millisecond and each run is
 * stopped by it, while every reading is at least the one before.
 */
static bool
test_readings_never_decrease(void)
{
	const char *name = "readings_never_decrease";
	uint64_t prev = smlm_nrf54l15_now(), end = prev + 200 * MS, at;
	uint32_t firings = 0;

	at = prev + MS / 2;
	while (prev < end) {
		uint64_t reading;

		smlm_nrf54l15_alarm(at);
		if (poll_stop()) {
			firings++;
			at = smlm_nrf54l15_now() + MS / 2;
		}
		reading = smlm_nrf54l15_now();
		if (reading < prev)
			return (test_fail(name, "reading decreased by",
			    (uint32_t)(prev - reading)));
		prev = reading;
	}
	disarm();
	if (firings < 100)
		return (test_fail(name, "too few firings", firings));
	return (true);
}

/*
 * A passed time, armed once over a prior value still in the future, stops
 * a poll at once: polls without arming again find the stop within the
 * bound.  Arming once matters: a second arming of a port that wrote the
 * halves in the wrong order would enable the first arming's value.
 */
static bool
test_passed_time_stops(void)
{
	const char *name = "passed_time_stops";
	uint64_t now = smlm_nrf54l15_now();
	bool stopped = false;

	/* The prior value armed, and any stop its arming made consumed. */
	smlm_nrf54l15_alarm(now + 1000 * MS);
	(void)poll_stop();
	smlm_nrf54l15_alarm(now - 1);
	while (!stopped && smlm_nrf54l15_now() < now + NEVER_BOUND)
		stopped = poll_stop();
	disarm();
	if (!stopped)
		return (test_fail(name, "no stop", 0));
	return (true);
}

/* A poll that sees the stop sees a clock at or past the time armed. */
static bool
test_not_early(void)
{
	const char *name = "not_early";
	uint64_t seen, at = smlm_nrf54l15_now() + 2 * MS;

	if (!wait_stop(at, &seen))
		return (test_fail(name, "never fired", 0));
	disarm();
	if (seen < at)
		return (test_fail(name, "fired early, ticks before",
		    (uint32_t)(at - seen)));
	return (true);
}

/*
 * A value that fired while masked, its interrupt pending, then replaced by
 * a later time: no stop before that later time, and one at it.
 */
static bool
test_replaced_after_firing(void)
{
	const char *name = "replaced_after_firing";
	uint64_t seen, later;

	mask();
	later = smlm_nrf54l15_now();
	smlm_nrf54l15_alarm(later - 1);
	while (!smlm_nrf54l15_alarm_pending())
		if (smlm_nrf54l15_now() >= later + NEVER_BOUND) {
			unmask();
			return (test_fail(name, "the passed value never fired",
			    0));
		}
	later = smlm_nrf54l15_now() + 5 * MS;
	smlm_nrf54l15_alarm(later);
	unmask();
	if (poll_stop() && smlm_nrf54l15_now() < later)
		return (test_fail(name, "the replaced value stopped", 0));
	if (!wait_stop(later, &seen))
		return (test_fail(name, "the new time never fired", 0));
	disarm();
	if (seen < later)
		return (test_fail(name, "stopped before the new time",
		    (uint32_t)(later - seen)));
	return (true);
}

/* Armed for at, no poll stops for 20 ms. */
static bool
never_fires(const char *name, const char *what, uint64_t at)
{
	uint64_t end = smlm_nrf54l15_now() + 20 * MS;

	while (smlm_nrf54l15_now() < end) {
		smlm_nrf54l15_alarm(at);
		if (poll_stop()) {
			disarm();
			return (test_fail(name, what, 0));
		}
	}
	return (true);
}

static bool
test_never_fire(void)
{
	const char *name = "never_fire";
	uint64_t now = smlm_nrf54l15_now();
	uint64_t limit = (uint64_t)1 << 52;

	return (never_fires(name, "a distant time fired", limit + now - 1000) &&
	    never_fires(name, "2^52 fired", limit) &&
	    never_fires(name, "SMLM_NEVER fired", SMLM_NEVER));
}

/*
 * A firing between runs costs the next run, which returns at once with
 * nothing spent, and no run after it.
 */
static bool
test_stale_firing_costs_one_run(void)
{
	const char *name = "stale_firing_costs_one_run";
	uint64_t at = smlm_nrf54l15_now() + MS;
	smlm_result_t result;

	smlm_nrf54l15_alarm(at);
	while (smlm_nrf54l15_now() < at + MS)
		;
	result = smlm_run(engine, 1000, SMLM_NEVER);
	if (result.reason != SMLM_RUN_STOP || result.spent != 0)
		return (test_fail(name, "first run's reason",
		    (uint32_t)result.reason));
	result = smlm_run(engine, 1000, SMLM_NEVER);
	if (result.reason != SMLM_RUN_IDLE)
		return (test_fail(name, "second run's reason",
		    (uint32_t)result.reason));
	return (true);
}

/* The port holds one engine, because it has one alarm. */
static bool
test_one_engine(void)
{
	const smlm_config_t config = { .apps = 1 };
	smlm_engine_t *second = NULL;
	smlm_err err = smlm_nrf54l15_init(&second, NULL, 0, &config);

	if (err != SMLM_ERR_PORT || second != NULL)
		return (test_fail("one_engine", "second engine's error",
		    (uint32_t)err));
	return (true);
}

static bool
run_case(void)
{
	bool ok = true;

	engine = test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return (false);
	ok &= test_report("one_engine", test_one_engine());
	ok &= test_report("passed_time_stops", test_passed_time_stops());
	ok &= test_report("readings_never_decrease",
	    test_readings_never_decrease());
	ok &= test_report("not_early", test_not_early());
	ok &= test_report("replaced_after_firing",
	    test_replaced_after_firing());
	ok &= test_report("never_fire", test_never_fire());
	ok &= test_report("stale_firing_costs_one_run",
	    test_stale_firing_costs_one_run());
	smlm_nrf54l15_quiesce();
	return (ok);
}

#elif defined(SMLM_NRF54L15_CASE_loop)

/* Device events the handler recorded; those the loop handled. */
static _Atomic uint32_t events;
static uint32_t handled;
static uint32_t last;

void
smlm_nrf54l15_device_irq(void)
{
	if (!smlm_nrf54l15_device_fired())
		return;
	atomic_fetch_add_explicit(&events, 1, memory_order_relaxed);
	smlm_nrf54l15_doorbell_ring();
}

/* An idle with nothing rung returns once wake has come, having slept. */
static bool
test_idle_until_wake(void)
{
	uint64_t wake = smlm_nrf54l15_now() + 2 * MS;
	uint32_t sleeps = 0;

	smlm_nrf54l15_doorbell_clear();
	while (smlm_nrf54l15_now() < wake) {
		smlm_nrf54l15_idle_until(wake);
		sleeps++;
	}
	if (sleeps == 0 || sleeps > 100)
		return (test_fail("idle_until_wake", "sleeps", sleeps));
	return (true);
}

/* A doorbell rung before the idle keeps it from sleeping at all. */
static bool
test_idle_rung_returns(void)
{
	smlm_nrf54l15_doorbell_clear();
	smlm_nrf54l15_doorbell_ring();
	smlm_nrf54l15_idle_until(SMLM_NEVER);
	return (true);
}

/*
 * The race the idle closes: the device's interrupt arrives, masked, before
 * the idle sleeps with no wake time; the sleep ends at once, and the
 * handler runs once the mask is lifted.
 */
static bool
test_idle_closes_the_race(void)
{
	const char *name = "idle_closes_the_race";
	uint32_t before = atomic_load_explicit(&events, memory_order_relaxed);

	smlm_nrf54l15_doorbell_clear();
	mask();
	smlm_nrf54l15_device_at(smlm_nrf54l15_now());
	smlm_nrf54l15_idle_until(SMLM_NEVER);
	if (atomic_load_explicit(&events, memory_order_relaxed) != before) {
		unmask();
		return (test_fail(name, "handler ran while masked", 0));
	}
	unmask();
	if (atomic_load_explicit(&events, memory_order_relaxed) != before + 1)
		return (test_fail(name, "handler did not run after the mask",
		    0));
	return (true);
}

/* The firmware's work: one device event handled, the next requested. */
static bool
firmware_work(void)
{
	if (handled == atomic_load_explicit(&events, memory_order_relaxed))
		return (false);
	handled++;
	if (handled < last)
		smlm_nrf54l15_device_at(smlm_nrf54l15_now() + MS);
	return (true);
}

/*
 * The host loop: clear, run a slice, do the firmware's work or sleep until
 * the run's wake time.  The engine has nothing to run, so every run returns
 * IDLE with no wake time, and only the device's doorbell wakes the loop.
 */
static bool
test_host_loop(void)
{
	const char *name = "host_loop";
	uint32_t sleeps = 0;

	handled = atomic_load_explicit(&events, memory_order_relaxed);
	last = handled + EVENTS;
	smlm_nrf54l15_device_at(smlm_nrf54l15_now() + MS);
	while (handled < last) {
		smlm_result_t result;

		smlm_nrf54l15_doorbell_clear();
		result = smlm_run(engine, 1000, smlm_nrf54l15_now() + MS);
		if (result.reason != SMLM_RUN_IDLE)
			return (test_fail(name, "run's reason",
			    (uint32_t)result.reason));
		if (firmware_work())
			continue;
		smlm_nrf54l15_idle_until(result.wake);
		sleeps++;
	}
	if (sleeps < EVENTS)
		return (test_fail(name, "sleeps", sleeps));
	return (true);
}

static bool
run_case(void)
{
	bool ok = true;

	engine = test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return (false);
	ok &= test_report("idle_until_wake", test_idle_until_wake());
	ok &= test_report("idle_rung_returns", test_idle_rung_returns());
	ok &= test_report("idle_closes_the_race", test_idle_closes_the_race());
	ok &= test_report("host_loop", test_host_loop());
	smlm_nrf54l15_device_off();
	smlm_nrf54l15_quiesce();
	return (ok);
}

#elif defined(SMLM_NRF54L15_CASE_post)

/* The handler's entries and refused posts; only the handler writes them. */
static _Atomic uint32_t fired;
static _Atomic uint32_t refused;

void
smlm_nrf54l15_device_irq(void)
{
	uint32_t n = atomic_load_explicit(&fired, memory_order_relaxed);
	const smlm_event_t event = { .kind = KIND, .value = n };

	if (!smlm_nrf54l15_device_fired())
		return;
	atomic_store_explicit(&fired, n + 1, memory_order_relaxed);
	if (!smlm_nrf54l15_post(0, &event))
		atomic_fetch_add_explicit(&refused, 1, memory_order_relaxed);
}

/* The device fires once, now, and its handler has run on return. */
static void
device_fire(void)
{
	uint32_t before = atomic_load_explicit(&fired, memory_order_relaxed);

	smlm_nrf54l15_device_at(0);
	while (atomic_load_explicit(&fired, memory_order_relaxed) == before)
		;
}

static smlm_ring_t *
ring(void)
{
	return (smlm_engine_ring(engine, 0));
}

/* Before an engine, a post from the handler or the thread posts nothing. */
static bool
test_post_before_init(void)
{
	const char *name = "post_before_init";
	const smlm_event_t event = { .kind = KIND };
	uint32_t before = atomic_load_explicit(&refused, memory_order_relaxed);

	device_fire();
	smlm_nrf54l15_device_off();
	if (atomic_load_explicit(&refused, memory_order_relaxed) != before + 1)
		return (test_fail(name, "handler's post not refused", 0));
	if (smlm_nrf54l15_post(0, &event))
		return (test_fail(name, "thread's post accepted", 0));
	return (true);
}

/* The port refuses to initialize over an enabled source. */
static bool
test_init_refuses_enabled_source(void)
{
	const smlm_config_t config = { .apps = 1 };
	smlm_engine_t *e = NULL;
	smlm_err err;

	smlm_nrf54l15_device_at(SMLM_NEVER - 1);
	err = smlm_nrf54l15_init(&e, NULL, 0, &config);
	smlm_nrf54l15_device_off();
	if (err != SMLM_ERR_PORT || e != NULL)
		return (test_fail("init_refuses_enabled_source", "error",
		    (uint32_t)err));
	return (true);
}

/* A posted record is admitted only at the next run's observation. */
static bool
test_admitted_at_next_observation(void)
{
	const char *name = "admitted_at_next_observation";
	uint32_t value = atomic_load_explicit(&fired, memory_order_relaxed);
	smlm_event_t out;
	smlm_result_t result;

	device_fire();
	if (smlm_ring_take(ring(), RECORDS, &out))
		return (test_fail(name, "taken before an observation", 0));
	result = smlm_run(engine, 1000, smlm_nrf54l15_now() + MS);
	if (result.reason != SMLM_RUN_IDLE)
		return (test_fail(name, "run's reason", (uint32_t)result.reason));
	if (!smlm_ring_take(ring(), RECORDS, &out) || out.kind != KIND ||
	    out.value != value)
		return (test_fail(name, "record admitted", value));
	if (smlm_ring_take(ring(), RECORDS, &out))
		return (test_fail(name, "a second record", out.value));
	return (true);
}

/* A full ring refuses the post and counts the loss, keeping the rest. */
static bool
test_full_ring_counts_loss(void)
{
	const char *name = "full_ring_counts_loss";
	uint32_t before = atomic_load_explicit(&refused, memory_order_relaxed);
	uint32_t first = atomic_load_explicit(&fired, memory_order_relaxed);
	smlm_event_t out;

	for (uint32_t i = 0; i <= RECORDS; i++)
		device_fire();
	if (atomic_load_explicit(&refused, memory_order_relaxed) != before + 1)
		return (test_fail(name, "refused posts",
		    atomic_load_explicit(&refused, memory_order_relaxed) -
		    before));
	if (smlm_ring_lost(ring()) != 1)
		return (test_fail(name, "losses", smlm_ring_lost(ring())));
	(void)smlm_run(engine, 1000, smlm_nrf54l15_now() + MS);
	for (uint32_t i = 0; i < RECORDS; i++)
		if (!smlm_ring_take(ring(), RECORDS, &out) ||
		    out.value != first + i)
			return (test_fail(name, "record", i));
	return (true);
}

/* After quiesce the device is off at its source and line, and no engine. */
static bool
test_quiesce_forgets_engine(void)
{
	const smlm_event_t event = { .kind = KIND };

	smlm_nrf54l15_device_at(SMLM_NEVER - 1);
	smlm_nrf54l15_quiesce();
	if (!smlm_nrf54l15_grtc_quiet() || !smlm_nrf54l15_lines_quiet())
		return (test_fail("quiesce_forgets_engine", "not quiet", 0));
	if (smlm_nrf54l15_post(0, &event))
		return (test_fail("quiesce_forgets_engine", "post accepted",
		    0));
	return (true);
}

static bool
run_case(void)
{
	const smlm_config_t config = { .apps = 1, .queues = 1,
	    .queue_records = RECORDS };
	bool ok = true;

	ok &= test_report("post_before_init", test_post_before_init());
	ok &= test_report("init_refuses_enabled_source",
	    test_init_refuses_enabled_source());
	engine = test_engine(&config);
	if (engine == NULL)
		return (false);
	ok &= test_report("admitted_at_next_observation",
	    test_admitted_at_next_observation());
	ok &= test_report("full_ring_counts_loss",
	    test_full_ring_counts_loss());
	ok &= test_report("quiesce_forgets_engine",
	    test_quiesce_forgets_engine());
	return (ok);
}

#elif defined(SMLM_NRF54L15_CASE_quiet)

/*
 * The first life, after the start line, leaves sources running as a reset
 * that reloads nothing may find them, masks interrupts and enters the reset
 * path as the core does, with the vector table's stack pointer and the
 * devices untouched, the block it opened marked for the re-entry.  The
 * reset path records no reset reason, so it keeps the block open, and the
 * second life, finding it, writes no ready line: it checks what the reset
 * path left and ends that block.
 */
enum {
	FILL = 0xaa,
	RECEIVE_BYTES = 16,
	TRANSMIT_BYTES = 64,
	/*
	 * Iterations of a loop that reads one register, at least a cycle
	 * each at 128 MHz: a bound of at least a second for the device's
	 * compare to pend and the transmit to start.
	 */
	WAIT = 128000000,
	/*
	 * The second life's wait for the runner's bytes, which come a
	 * fraction of a second after the line that asks for them.
	 */
	RUNNER_WAIT = 1000 * MS,
};

#define	QUIET_SEND	"quiet send"

extern uint32_t smlm_nrf54l15_stack_top[];
void	smlm_nrf54l15_reset(void);

/*
 * What survives the re-entry with the block: the device handler's entries
 * since the first life zeroed them, and the buffer of the receive the first
 * life armed, filled with FILL, which no byte may reach.  The transmit's
 * buffer is cleared by the second life's startup, after the transmit is
 * stopped.
 */
[[gnu::section(".noinit")]] static _Atomic uint32_t entries;
[[gnu::section(".noinit")]] static uint8_t receive_buffer[RECEIVE_BYTES];
static uint8_t transmit_buffer[TRANSMIT_BYTES];

void
smlm_nrf54l15_device_irq(void)
{
	smlm_nrf54l15_device_off();
	atomic_store_explicit(&entries,
	    atomic_load_explicit(&entries, memory_order_relaxed) + 1,
	    memory_order_relaxed);
}

/* Waits up to WAIT reads for *event to be set; reports whether it was. */
static bool
wait_set(volatile uint32_t *event)
{
	for (uint32_t i = 0; i < WAIT; i++)
		if (*event != 0)
			return (true);
	return (false);
}

/*
 * The UARTE's receive armed into receive_buffer and a transmit of
 * TRANSMIT_BYTES started, with the transmit's pin disconnected first, so
 * none of its bytes reach the line or the block's checksum; the pin stays
 * idle high as startup's console set it.  The last line is drained before
 * the UARTE is disabled to change the pin, so it leaves whole.
 */
static bool
uarte_running(void)
{
	smlm_nrf54l15_console_drain();
	NRF_UARTE20_S->ENABLE = UARTE_ENABLE_ENABLE_Disabled <<
	    UARTE_ENABLE_ENABLE_Pos;
	NRF_UARTE20_S->PSEL.TXD = UARTE_PSEL_TXD_CONNECT_Disconnected <<
	    UARTE_PSEL_TXD_CONNECT_Pos;
	NRF_UARTE20_S->ENABLE = UARTE_ENABLE_ENABLE_Enabled <<
	    UARTE_ENABLE_ENABLE_Pos;
	if (!smlm_nrf54l15_receive_arm(receive_buffer, RECEIVE_BYTES))
		return (false);
	NRF_UARTE20_S->DMA.TX.PTR = (uint32_t)(uintptr_t)transmit_buffer;
	NRF_UARTE20_S->DMA.TX.MAXCNT = TRANSMIT_BYTES;
	NRF_UARTE20_S->EVENTS_DMA.TX.READY = 0;
	__DSB();
	NRF_UARTE20_S->TASKS_DMA.TX.START = 1;
	return (wait_set(&NRF_UARTE20_S->EVENTS_DMA.TX.READY));
}

/*
 * The first life: the device's compare pending under the mask with its
 * interrupt and line enabled, the UARTE's receive and transmit running;
 * then the reset path again.  A source it cannot leave running fails the
 * case in this life.
 */
static void
leave_sources_running(void)
{
	const char *name = "leave_sources_running";

	atomic_store_explicit(&entries, 0, memory_order_relaxed);
	for (size_t i = 0; i < RECEIVE_BYTES; i++)
		receive_buffer[i] = FILL;
	mask();
	smlm_nrf54l15_device_at(0);
	for (uint32_t i = 0; i < WAIT &&
	    !NVIC_GetPendingIRQ(SMLM_NRF54L15_IRQ_DEVICE); i++)
		;
	if (!NVIC_GetPendingIRQ(SMLM_NRF54L15_IRQ_DEVICE)) {
		(void)test_fail(name, "device not pending", 0);
		return;
	}
	(void)test_report(name, true);
	if (!uarte_running()) {
		/* The console's pin back on the line, for the failure's line. */
		smlm_nrf54l15_console_stop();
		NRF_UARTE20_S->ENABLE = UARTE_ENABLE_ENABLE_Disabled <<
		    UARTE_ENABLE_ENABLE_Pos;
		smlm_nrf54l15_console_init();
		(void)test_fail(name, "uarte not running", 0);
		return;
	}
	smlm_nrf54l15_block_reenter();
	__asm__ volatile ("msr msp, %0\n\tbx %1" : :
	    "r"(smlm_nrf54l15_stack_top), "r"(smlm_nrf54l15_reset) : "memory");
	__builtin_unreachable();
}

/*
 * The second life, after startup unmasked: no handler ran, so nothing was
 * left pending, and the compare and every line are off.
 */
static bool
test_reset_quiets_sources(void)
{
	const char *name = "reset_quiets_sources";
	uint32_t ran = atomic_load_explicit(&entries, memory_order_relaxed);
	bool ok = true;

	if (ran != 0)
		ok = test_fail(name, "device's handler ran", ran);
	if (!smlm_nrf54l15_grtc_quiet())
		ok = test_fail(name, "grtc not quiet", 0);
	if (!smlm_nrf54l15_lines_quiet())
		ok = test_fail(name, "lines not quiet", 0);
	return (ok);
}

/*
 * The second life: the first life's receive has stopped.  A stopped receive
 * ends its transaction with nothing received, so its count reads zero; a
 * receive never stopped leaves the count of the transaction before it, the
 * runner's line.  A receiver still running takes the bytes the runner sends
 * after the line asking for them into its FIFO, raising RXDRDY and, with
 * no buffer behind it, OVERRUN.  No byte reaches the first life's buffer either way.
 */
static bool
test_receive_stopped(void)
{
	const char *name = "receive_stopped";
	uint32_t amount = NRF_UARTE20_S->DMA.RX.AMOUNT;
	uint64_t until;
	uint32_t errors;
	bool ok = true;

	if (amount != 0)
		ok = test_fail(name, "count", amount);
	NRF_UARTE20_S->ERRORSRC = NRF_UARTE20_S->ERRORSRC;
	NRF_UARTE20_S->EVENTS_RXDRDY = 0;
	(void)smlm_nrf54l15_write_out(QUIET_SEND);
	until = smlm_nrf54l15_now() + RUNNER_WAIT;
	while (smlm_nrf54l15_now() < until)
		;
	errors = NRF_UARTE20_S->ERRORSRC;
	if ((errors & UARTE_ERRORSRC_OVERRUN_Msk) != 0)
		ok = test_fail(name, "overrun", errors);
	if (NRF_UARTE20_S->EVENTS_RXDRDY != 0)
		ok = test_fail(name, "byte received", 0);
	for (size_t i = 0; i < RECEIVE_BYTES; i++)
		if (receive_buffer[i] != FILL)
			ok = test_fail(name, "buffer written", (uint32_t)i);
	return (ok);
}

/* The second life: an engine initializes on what the reset path left. */
static bool
test_engine_initializes(void)
{
	engine = test_engine(&(const smlm_config_t){ .apps = 1 });
	if (engine == NULL)
		return (false);
	smlm_nrf54l15_quiesce();
	return (true);
}

static bool
run_case(void)
{
	bool ok = true;

	ok &= test_report("reset_quiets_sources", test_reset_quiets_sources());
	ok &= test_report("receive_stopped", test_receive_stopped());
	ok &= test_report("engine_initializes", test_engine_initializes());
	return (ok);
}

#else
#error "no SMLM_NRF54L15_CASE_ for this build"
#endif

void
smlm_nrf54l15_fault_lines(void)
{
}

void
smlm_nrf54l15_main(void)
{
	bool ok;

#if defined(SMLM_NRF54L15_CASE_quiet)
	/* Only the second life finds a block open at its start. */
	if (!smlm_nrf54l15_block_open()) {
		smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);
		leave_sources_running();
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 1);
	}
#else
	smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);
#endif
	ok = run_case();
	smlm_nrf54l15_run_end(ok ? SMLM_RUN_RESULT_PASSED :
	    SMLM_RUN_RESULT_FAILED, ok ? 0 : 1);
}
