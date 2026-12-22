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
 * (test_measure.h); a refused window ends the run as failed.  Times across a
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
 *             Built with SMLM_NRF54L15_SEED_COUNTER_PAUSED, the cycle
 *             counter is off for part of a window;
 *   dispatch  the interpreter over a hand-assembled loop of three steps,
 *             its bytecode in RRAM, read through the cache, and in RAM,
 *             with fuel charged at every step and by block, the
 *             interpreter's own code always in RRAM; and how far the main
 *             stack grows over admission and over the interpreter's call;
 *             built once for each dispatch strategy.
 *
 * A status per failure: 3, a window refused; 4, a quantity that cannot be
 * (an interrupt before its compare, an idle that returned early, a receive
 * that failed, a program with another result); 5, no stack mark.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "nrf54l15.h"
#include "smlmicro.h"
#include "test_measure.h"
#if defined(SMLM_NRF54L15_CASE_costs)
#include "test_device.h"
#elif defined(SMLM_NRF54L15_CASE_dispatch)
#include "admission.h"
#include "interp.h"
#include "smlm_isa.h"
#include "units.h"
#endif

enum {
	STATUS_WINDOW = 3,
	STATUS_IMPOSSIBLE = 4,
	STATUS_NO_MARK = 5,
};

static const char cycles_unit[] = "cycles";
static const char bytes_unit[] = "bytes";

/* Ends the run as failed, with what as its last line. */
[[noreturn]] static void
give_up(uint32_t status, const char *what)
{
	(void)smlm_nrf54l15_write_out(what);
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, status);
}

static void
close_window(const char *name, smlm_nrf54l15_edge_t open)
{
	if (!smlm_nrf54l15_window_close(name, open))
		give_up(STATUS_WINDOW, "window refused");
}

/* How far the stack grew since the paint, as one sample of figure. */
static void
sample_mark(smlm_nrf54l15_figure_t *figure)
{
	uint32_t mark = smlm_nrf54l15_stack_mark();

	if (mark == 0)
		give_up(STATUS_NO_MARK, "no stack mark");
	smlm_nrf54l15_sample(figure, mark);
}

enum { PROBE_BYTES = 512 };

/* Writes every byte of a frame of PROBE_BYTES. */
[[gnu::noinline]] static void
write_deep_frame(void)
{
	volatile uint8_t frame[PROBE_BYTES];

	for (size_t i = 0; i < sizeof(frame); i++)
		frame[i] = (uint8_t)i;
}

/*
 * The check of the mark itself: it finds a frame known to be written, and
 * nothing far below it.
 */
static void
check_mark(void)
{
	uint32_t mark;

	smlm_nrf54l15_stack_paint();
	write_deep_frame();
	mark = smlm_nrf54l15_stack_mark();
	if (mark < PROBE_BYTES || mark > PROBE_BYTES + SMLM_NRF54L15_STACK_GAP)
		give_up(STATUS_NO_MARK, "the stack mark misses a frame");
}

#if defined(SMLM_NRF54L15_CASE_costs)

enum {
	MS = SMLM_NRF54L15_TICK_HZ / 1000,
	SAMPLES = 1000,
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
	uint32_t entered = smlm_nrf54l15_cycles();

	if (!smlm_nrf54l15_device_fired())
		return;
	handler_cycles = entered;
	handled = true;
	smlm_nrf54l15_doorbell_ring();
}

/* A window of a wait alone, ticks long. */
static void
cross_check(const char *name, uint32_t ticks)
{
	smlm_nrf54l15_edge_t open = smlm_nrf54l15_edge();

#ifdef SMLM_NRF54L15_SEED_COUNTER_PAUSED
	/* Seeded fault: the counter off for the window's first ten ticks. */
	DWT->CTRL &= ~DWT_CTRL_CYCCNTENA_Msk;
	while (smlm_nrf54l15_now() < open.ticks + 10)
		;
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
#endif
	while (smlm_nrf54l15_now() < open.ticks + ticks)
		;
	close_window(name, open);
}

/*
 * Two loads of the cycle counter with nothing between them, and with one
 * reading of the engine's clock: each figure includes one timestamp's cost,
 * as every other cycle count does.
 */
static void
measure_readings(void)
{
	smlm_nrf54l15_figure_t timestamp = { 0 }, now = { 0 };
	smlm_nrf54l15_edge_t open = smlm_nrf54l15_edge();

	for (int i = 0; i < SAMPLES; i++) {
		uint32_t start = smlm_nrf54l15_cycles();
		uint32_t end = smlm_nrf54l15_cycles();

		smlm_nrf54l15_sample(&timestamp, end - start);
	}
	for (int i = 0; i < SAMPLES; i++) {
		uint32_t start = smlm_nrf54l15_cycles();
		uint32_t end;

		(void)smlm_nrf54l15_now();
		end = smlm_nrf54l15_cycles();
		smlm_nrf54l15_sample(&now, end - start);
	}
	close_window("readings", open);
	smlm_nrf54l15_write_figure("timestamp", cycles_unit, 1, &timestamp);
	smlm_nrf54l15_write_figure("now", cycles_unit, 1, &now);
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
	smlm_nrf54l15_figure_t entry = { 0 }, late = { 0 };
	smlm_nrf54l15_edge_t open = smlm_nrf54l15_edge();

	for (int i = 0; i < WAKES; i++) {
		smlm_nrf54l15_edge_t edge = smlm_nrf54l15_edge();
		uint32_t due = edge.cycles - edge.late +
		    LEAD * SMLM_NRF54L15_CYCLES_PER_TICK;

		handled = false;
		smlm_nrf54l15_device_at(edge.ticks + LEAD);
		while (!handled)
			;
		if ((int32_t)(handler_cycles - due) < 0)
			give_up(STATUS_IMPOSSIBLE,
			    "an interrupt came before its compare");
		smlm_nrf54l15_sample(&entry, handler_cycles - due);
		smlm_nrf54l15_sample(&late, edge.late);
	}
	smlm_nrf54l15_device_off();
	close_window("interrupt", open);
	smlm_nrf54l15_write_figure("compare_to_handler", cycles_unit, 1,
	    &entry);
	smlm_nrf54l15_write_figure("edge_late", cycles_unit, 1, &late);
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
	smlm_nrf54l15_figure_t wake = { 0 }, device = { 0 };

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
			give_up(STATUS_IMPOSSIBLE, "the idle returned early");
		smlm_nrf54l15_sample(by_device ? &device : &wake,
		    (uint32_t)(seen - due));
	}
	smlm_nrf54l15_device_off();
	smlm_nrf54l15_write_figure("idle_wake", ticks_unit, 1, &wake);
	smlm_nrf54l15_write_figure("idle_device_wake", ticks_unit, 1, &device);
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
	smlm_nrf54l15_figure_t transmit = { 0 };
	smlm_nrf54l15_edge_t open = smlm_nrf54l15_edge();
	uint32_t start = smlm_nrf54l15_cycles();
	bool sent = smlm_nrf54l15_write(bytes, TRANSMIT_BYTES);

	smlm_nrf54l15_sample(&transmit, smlm_nrf54l15_cycles() - start);
	(void)smlm_nrf54l15_write("\n", 1);
	if (!sent)
		give_up(STATUS_IMPOSSIBLE, "the transmit failed");
	close_window("transmit", open);
	smlm_nrf54l15_write_figure("transmit", cycles_unit, TRANSMIT_BYTES,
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
	smlm_nrf54l15_figure_t arm = { 0 }, receive = { 0 };
	smlm_nrf54l15_edge_t open = smlm_nrf54l15_edge();
	uint32_t start, first;
	uint64_t until;
	bool armed;

	NRF_UARTE20_S->EVENTS_RXDRDY = 0;
	start = smlm_nrf54l15_cycles();
	armed = smlm_nrf54l15_receive_arm(buffer, sizeof(buffer));
	smlm_nrf54l15_sample(&arm, smlm_nrf54l15_cycles() - start);
	if (!armed)
		give_up(STATUS_IMPOSSIBLE, "the receive was refused");
	close_window("receive_arm", open);
	smlm_nrf54l15_write_figure("receive_arm", cycles_unit, 1, &arm);
	(void)smlm_nrf54l15_write_out("measure send");
	open = smlm_nrf54l15_edge();
	if (NRF_UARTE20_S->EVENTS_RXDRDY != 0)
		give_up(STATUS_IMPOSSIBLE, "bytes came before the window");
	until = open.ticks + RECEIVE_WAIT;
	while (NRF_UARTE20_S->EVENTS_RXDRDY == 0 && smlm_nrf54l15_now() < until)
		;
	first = smlm_nrf54l15_cycles();
	while (!smlm_nrf54l15_receive_done() && smlm_nrf54l15_now() < until)
		;
	smlm_nrf54l15_sample(&receive, smlm_nrf54l15_cycles() - first);
	if (!smlm_nrf54l15_receive_done())
		give_up(STATUS_IMPOSSIBLE, "the runner's bytes never came");
	smlm_nrf54l15_receive_stop();
	for (size_t i = 0; i < sizeof(buffer); i++)
		if (buffer[i] != (uint8_t)expected[i])
			give_up(STATUS_IMPOSSIBLE, "other bytes came");
	close_window("receive", open);
	smlm_nrf54l15_write_figure("receive", cycles_unit, RECEIVE_BYTES - 1,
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
	smlm_nrf54l15_figure_t figure = { 0 };
	smlm_engine_t *engine = NULL;
	uint32_t stops = 0;

	smlm_nrf54l15_stack_paint();
	if (smlm_nrf54l15_init(&engine, arenas, 1, &config) != SMLM_OK)
		give_up(STATUS_IMPOSSIBLE, "no engine");
	for (int i = 0; i < WAKES; i++) {
		uint64_t due = smlm_nrf54l15_now() + LEAD;

		smlm_nrf54l15_alarm(due);
		while (smlm_nrf54l15_now() < due + LEAD)
			if (smlm_run(engine, 0, SMLM_NEVER).reason ==
			    SMLM_RUN_STOP)
				stops++;
	}
	if (stops == 0)
		give_up(STATUS_IMPOSSIBLE, "the alarm stopped no run");
	smlm_nrf54l15_alarm(SMLM_NEVER);
	smlm_nrf54l15_doorbell_clear();
	smlm_nrf54l15_device_at(smlm_nrf54l15_now() + LEAD);
	smlm_nrf54l15_idle_until(SMLM_NEVER);
	smlm_nrf54l15_device_off();
	smlm_nrf54l15_quiesce();
	sample_mark(&figure);
	smlm_nrf54l15_write_figure("stack_engine", bytes_unit, 1, &figure);
}

static void
run_case(void)
{
	cross_check("wait_1ms", MS);
	cross_check("wait_10ms", 10 * MS);
	cross_check("wait_50ms", 50 * MS);
	measure_readings();
	measure_interrupt();
	measure_idle();
	measure_transmit();
	measure_receive();
	check_mark();
	measure_engine_stack();
}

#elif defined(SMLM_NRF54L15_CASE_dispatch)

enum {
	/* The loop's rounds: about ten milliseconds of dispatches. */
	ROUNDS = 10000,
	/* Three steps before the loop, three each round, and the HALT. */
	DISPATCHES = 3 + 3 * ROUNDS + 1,
	RUNS = 5,
	CODE_BYTES = 22,
	CODE_UNITS = CODE_BYTES / 2,
	SLOTS = 3,
	FUEL = 1 << 30,
};

/* One code unit, low byte first: the opcode and its two slot operands. */
#define	UNIT(opcode, a, b)	(uint8_t)((a) << 4 | (b)), (opcode)
#define	VALUE(value)		(uint8_t)(value), (uint8_t)((value) >> 8)

/*
 * The sum of the numbers from ROUNDS down to 1, modulo 2^32:
 *         LI r0,ROUNDS; LI r1,0; LI r2,1
 *   loop: ADD r1,r0; SUB r0,r2; JNZ r0,loop
 *         HALT r1
 */
static const uint8_t code_rram[CODE_BYTES] = {
	UNIT(SMLM_ISA_OPCODE_LI, 0, 0), VALUE(ROUNDS),
	UNIT(SMLM_ISA_OPCODE_LI, 1, 0), VALUE(0),
	UNIT(SMLM_ISA_OPCODE_LI, 2, 0), VALUE(1),
	UNIT(SMLM_ISA_OPCODE_ADD, 1, 0),
	UNIT(SMLM_ISA_OPCODE_SUB, 0, 2),
	UNIT(SMLM_ISA_OPCODE_JNZ, 0, 0), VALUE(-4),
	UNIT(SMLM_ISA_OPCODE_HALT, 1, 0),
};
static const uint32_t sum = (uint32_t)ROUNDS * (ROUNDS + 1) / 2;

/* The function table: one function, its entry at 0 and its last slot. */
static const uint8_t table[] = { 0, 0, 0, SLOTS - 1 };

static uint8_t code_ram[CODE_BYTES];
static uint8_t scratch[CODE_BYTES];
static smlm_advance_t advances[CODE_UNITS];
static smlm_code_storage_t code_storage;
static smlm_process_storage_t process_storage;
static uint32_t slots[SLOTS];

/* How far the stack grew in each admission and in each interpreter's call. */
static smlm_nrf54l15_figure_t stack_admit, stack_interpret;

/*
 * RUNS runs of the program at code, each a process started afresh and run
 * to its HALT by one call, which is the sample: its entry and return are
 * spread over DISPATCHES.
 */
static void
measure_loop(const char *name, const uint8_t code[CODE_BYTES], bool by_block)
{
	const smlm_sections_t sections = {
		.table = table,
		.table_bytes = sizeof(table),
		.code = code,
		.code_bytes = CODE_BYTES,
	};
	smlm_nrf54l15_figure_t figure = { 0 };
	const smlm_code_t *admitted;
	smlm_nrf54l15_edge_t open;
	smlm_refusal_t refusal;

	smlm_nrf54l15_stack_paint();
	if (smlm_admission_scratch_bytes(CODE_BYTES) > sizeof(scratch) ||
	    smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    sizeof(scratch), by_block ? advances : NULL, CODE_UNITS,
	    &code_storage, &admitted, &refusal) != SMLM_ADMITTED)
		give_up(STATUS_IMPOSSIBLE, "the program was refused");
	sample_mark(&stack_admit);
	open = smlm_nrf54l15_edge();
	for (int i = 0; i < RUNS; i++) {
		const smlm_start_t request = {
			.code = admitted,
			.stack = slots,
			.entry = smlm_function_id(0),
			.stack_words = smlm_words(SLOTS),
		};
		smlm_process_t *process;
		smlm_call_t call;
		uint32_t start;

		if (!smlm_process_start(&request, &process_storage,
		    &process).started)
			give_up(STATUS_IMPOSSIBLE, "the process did not start");
		smlm_nrf54l15_stack_paint();
		start = smlm_nrf54l15_cycles();
		call = smlm_interpret(process, smlm_fuel(FUEL));
		smlm_nrf54l15_sample(&figure, smlm_nrf54l15_cycles() - start);
		sample_mark(&stack_interpret);
		if (call.result != SMLM_ISA_RESULT_HALTED || call.value != sum)
			give_up(STATUS_IMPOSSIBLE, "the loop's sum is wrong");
	}
	close_window(name, open);
	smlm_nrf54l15_write_figure(name, cycles_unit, DISPATCHES, &figure);
}

static void
run_case(void)
{
	for (size_t i = 0; i < CODE_BYTES; i++)
		code_ram[i] = code_rram[i];
	check_mark();
	measure_loop("step_charged_rram", code_rram, false);
	measure_loop("block_charged_rram", code_rram, true);
	measure_loop("step_charged_ram", code_ram, false);
	measure_loop("block_charged_ram", code_ram, true);
	smlm_nrf54l15_write_figure("stack_admit", bytes_unit, 1, &stack_admit);
	smlm_nrf54l15_write_figure("stack_interpret", bytes_unit, 1,
	    &stack_interpret);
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
	smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);
	smlm_nrf54l15_cycles_start();
	run_case();
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
}
