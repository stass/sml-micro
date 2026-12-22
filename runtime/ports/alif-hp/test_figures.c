/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP core's measurement firmware, one case per build
 * (SMLM_ALIF_HP_CASE_<name>).  Cycle counts are taken with one load of the
 * cycle counter at each end, inside a window checked against the engine's
 * clock (measure.h); a refused window ends the run as failed.  Times across
 * a sleep are the clock's ticks, with no window and no cycles.  A run whose
 * caches are not both on ends as failed.
 *
 *   costs     windows of a wait alone, from 1 ms to 1 s: the cross-check;
 *             the cost of a timestamp and of one reading of the engine's
 *             clock; the port's functions that run with interrupts masked;
 *             a pended interrupt, and a compare, to its handler's first
 *             statement, and the handler; and the idle's return after its
 *             wake time.  Built with SMLM_MEASURE_SEED_COUNTER_PAUSED, the
 *             cycle counter is off for part of a window; built over a port
 *             that states half its tick rate, no window agrees;
 *   dispatch  the interpreter over a hand-assembled loop of three steps,
 *             its bytecode in ITCM and in DTCM, with fuel charged at every
 *             step and by block, the interpreter's own code always in ITCM;
 *             what the core's event counters count over the same calls; and
 *             how far the main stack grows over admission and over the
 *             interpreter's call; built once for each dispatch strategy;
 *   programs  the interpreter over compiled programs (measure_programs.h),
 *             their images, heap and stack in DTCM and the interpreter in
 *             ITCM, with the same events; built once for each strategy, and
 *             only when a measurement asks for it.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "measure.h"
#include "test_support.h"
#include "unstopped.h"
#if defined(SMLM_ALIF_HP_CASE_dispatch)
#include "measure_loop.h"
#elif defined(SMLM_ALIF_HP_CASE_programs)
#include "measure_programs.h"
#endif

static smlm_alif_hp_run_t run;

void
smlm_measure_write(const char *text)
{
	smlm_alif_hp_run_out(&run, text);
}

void
smlm_measure_give_up(uint32_t status, const char *what)
{
	smlm_measure_write(what);
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_FAILED, status);
}

/*
 * The barriers keep each reading complete before the next begins, so the
 * counter was sampled between the two of the cycle counter.
 */
smlm_measure_edge_t
smlm_measure_edge(void)
{
	uint32_t primask = __get_PRIMASK();
	uint32_t first, count, last;
	uint64_t before;

	__disable_irq();
	before = smlm_alif_hp_now();
	first = smlm_measure_cycles();
	__DSB();
	count = smlm_alif_hp_counter();
	__DSB();
	last = smlm_measure_cycles();
	__set_PRIMASK(primask);
	if (last - first >= SMLM_MEASURE_SLACK)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "an edge was read too late");
	return ((smlm_measure_edge_t){
		.ticks = before + (count - (uint32_t)before),
		.cycles = last,
		.late = last - first,
	});
}

#if defined(SMLM_ALIF_HP_CASE_costs)

enum {
	MS = SMLM_ALIF_HP_TICK_HZ / 1000,
	SAMPLES = 1000,
	WAKES = 100,
	/* From arming a deadline to it: many settlings. */
	LEAD = 4000,
};

/*
 * The timer's handler, which the link puts in the port's place in the
 * vector table (--wrap), over the port's own.
 */
void	__real_smlm_alif_hp_timer_irq(void);
void	__wrap_smlm_alif_hp_timer_irq(void);

/* The handler's first and last cycle counts, and whether it has run. */
static volatile uint32_t handler_entered, handler_left;
static volatile bool handled;

void
__wrap_smlm_alif_hp_timer_irq(void)
{
	uint32_t entered = smlm_measure_cycles();

	__real_smlm_alif_hp_timer_irq();
	handler_left = smlm_measure_cycles();
	handler_entered = entered;
	handled = true;
}

/*
 * One alarm set lead ticks from now.  Interrupts are masked around the
 * sample, so no handler lies in it; an event pending by then is taken after.
 */
static void
sample_alarm(smlm_measure_figure_t *figure, uint64_t lead)
{
	uint32_t start, end;
	uint64_t at;

	__disable_irq();
	at = lead == SMLM_NEVER ? SMLM_NEVER : smlm_alif_hp_now() + lead;
	start = smlm_measure_cycles();
	smlm_alif_hp_alarm(at);
	end = smlm_measure_cycles();
	__enable_irq();
	smlm_measure_sample(figure, end - start);
}

/* One idle until lead ticks from now, which must have no cause to sleep. */
static void
sample_idle(smlm_measure_figure_t *figure, uint64_t lead)
{
	uint64_t wake = smlm_alif_hp_now() + lead;
	uint32_t start = smlm_measure_cycles();

	smlm_alif_hp_idle_until(wake);
	smlm_measure_sample(figure, smlm_measure_cycles() - start);
}

/*
 * The port's functions that mask interrupts while an engine runs or its host
 * loop waits, but for the clock's reading, which has its own figure: an
 * alarm far ahead, one nearer than the timer's delta, one already due, which
 * requests the engine's stop, and none; and the idle that never sleeps, its
 * mask held over two settlings, with the doorbell rung, and with its wake
 * time already reached, which reads the clock between them too.  Each figure
 * is the whole call, so no less than the time it is masked.  Starting the
 * clock and the engine mask as well, before any run.
 */
static void
measure_masked(void)
{
	enum { ALARMS = 4 };
	static const struct {
		const char	*name;
		uint64_t	lead;
	} alarms[ALARMS] = {
		{ "alarm_far", MS },
		/* Still ahead when the settling reads the counter. */
		{ "alarm_near", SMLM_ALIF_HP_DELTA_TICKS - 1 },
		{ "alarm_due", 0 },
		{ "alarm_never", SMLM_NEVER },
	};
	smlm_measure_figure_t set[ALARMS] = { 0 }, rung = { 0 }, due = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();

	for (size_t i = 0; i < ALARMS * SAMPLES; i++)
		sample_alarm(&set[i % ALARMS], alarms[i % ALARMS].lead);
	smlm_alif_hp_doorbell_ring();
	for (int i = 0; i < SAMPLES; i++)
		sample_idle(&rung, MS);
	smlm_alif_hp_doorbell_clear();
	for (int i = 0; i < SAMPLES; i++)
		sample_idle(&due, 0);
	smlm_measure_window_close("masked", open);
	for (size_t i = 0; i < ALARMS; i++)
		smlm_measure_write_figure(alarms[i].name, "cycles", 1, &set[i]);
	smlm_measure_write_figure("idle_rung", "cycles", 1, &rung);
	smlm_measure_write_figure("idle_due", "cycles", 1, &due);
}

/*
 * The timer's line pended by the thread, from before the write that pends
 * it to the handler's first statement; and the handler, which then finds no
 * deadline.
 */
static void
measure_entry(void)
{
	smlm_measure_figure_t entry = { 0 }, handler = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();

	for (int i = 0; i < SAMPLES; i++) {
		uint32_t start;

		handled = false;
		start = smlm_measure_cycles();
		NVIC_SetPendingIRQ(SMLM_ALIF_HP_IRQ_TIMER);
		while (!handled)
			;
		smlm_measure_sample(&entry, handler_entered - start);
		smlm_measure_sample(&handler, handler_left - handler_entered);
	}
	smlm_measure_window_close("entry", open);
	smlm_measure_write_figure("pend_to_handler", "cycles", 1, &entry);
	smlm_measure_write_figure("handler", "cycles", 1, &handler);
}

/*
 * From a deadline to the handler's first statement, the thread spinning,
 * and that handler, which takes the deadline and requests the engine's
 * stop.  The deadline's time in cycles is counted on from the earliest the
 * counter can have been read, which makes a sample long by up to the figure
 * `edge_late`: the true time lies between the difference of the two and the
 * sample, and an interrupt early by less than that goes unseen.
 */
static void
measure_compare(void)
{
	smlm_measure_figure_t entry = { 0 }, handler = { 0 }, late = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();

	for (int i = 0; i < WAKES; i++) {
		smlm_measure_edge_t edge = smlm_measure_edge();
		uint32_t due = edge.cycles - edge.late +
		    LEAD * SMLM_MEASURE_CYCLES_PER_TICK;

		handled = false;
		smlm_alif_hp_alarm(edge.ticks + LEAD);
		while (!handled)
			;
		if ((int32_t)(handler_entered - due) < 0)
			smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
			    "an interrupt came before its compare");
		smlm_measure_sample(&entry, handler_entered - due);
		smlm_measure_sample(&handler, handler_left - handler_entered);
		smlm_measure_sample(&late, edge.late);
	}
	smlm_measure_window_close("compare", open);
	smlm_measure_write_figure("compare_to_handler", "cycles", 1, &entry);
	smlm_measure_write_figure("handler_deadline", "cycles", 1, &handler);
	smlm_measure_write_figure("edge_late", "cycles", 1, &late);
}

/*
 * The idle until its wake time a millisecond ahead: from that time to the
 * idle's return, in ticks, the reading of the clock after it included.
 */
static void
measure_idle(void)
{
	smlm_measure_figure_t wake = { 0 };

	for (int i = 0; i < WAKES; i++) {
		uint64_t due = smlm_alif_hp_now() + MS, seen;

		handled = false;
		smlm_alif_hp_idle_until(due);
		seen = smlm_alif_hp_now();
		if (seen < due)
			smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
			    "the idle returned early");
		if (!handled)
			smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
			    "the idle returned with no interrupt");
		smlm_measure_sample(&wake, (uint32_t)(seen - due));
	}
	smlm_measure_write_figure("idle_wake", "ticks", 1, &wake);
}

static void
run_case(void)
{
	/* The engine whose stop the alarms request. */
	(void)smlm_alif_hp_test_engine(&run);
	smlm_measure_wait("wait_1ms", MS);
	smlm_measure_wait("wait_50ms", 50 * MS);
	smlm_measure_wait("wait_1s", 1000 * MS);
	smlm_measure_readings();
	measure_masked();
	measure_entry();
	measure_compare();
	measure_idle();
}

#elif defined(SMLM_ALIF_HP_CASE_dispatch) || defined(SMLM_ALIF_HP_CASE_programs)

/* The events, each counted over a run of its own. */
static const struct {
	const char	*name;
	uint32_t	event;
} events[] = {
	{ "instructions", ARM_PMU_INST_RETIRED },
	{ "branches", ARM_PMU_BR_RETIRED },
	{ "branches_missed", ARM_PMU_BR_MIS_PRED_RETIRED },
	{ "frontend_stalls", ARM_PMU_STALL_FRONTEND },
	{ "backend_stalls", ARM_PMU_STALL_BACKEND },
	{ "data_refills", ARM_PMU_L1D_CACHE_REFILL },
};

/* CMSIS-Core's own mask for this bit names an undefined position. */
#define	PMU_FREEZE_ON_OVERFLOW	(1u << PMU_CTRL_FRZ_ON_OV_Pos)

/*
 * Puts the event counters in a known state, which a reset does not: an
 * overflow freezes no counter, which would break the chained pair, and none
 * of the trace unit's own counters shares them.
 */
static void
events_init(void)
{
	DWT->CTRL &= ~(DWT_CTRL_CPIEVTENA_Msk | DWT_CTRL_EXCEVTENA_Msk |
	    DWT_CTRL_SLEEPEVTENA_Msk | DWT_CTRL_LSUEVTENA_Msk |
	    DWT_CTRL_FOLDEVTENA_Msk);
	PMU->CTRL &= ~PMU_FREEZE_ON_OVERFLOW;
}

/* Counts event in counter 0, its overflows in counter 1, from zero. */
static void
events_start(uint32_t event)
{
	ARM_PMU_CNTR_Disable(3);
	ARM_PMU_Set_CNTR_OVS(3);
	ARM_PMU_Set_EVTYPER(0, event);
	ARM_PMU_Set_EVTYPER(1, ARM_PMU_CHAIN);
	ARM_PMU_EVCNTR_ALL_Reset();
	ARM_PMU_Enable();
	__DSB();
	ARM_PMU_CNTR_Enable(3);
	__ISB();
}

static uint32_t
events_stop(void)
{
	__DSB();
	ARM_PMU_CNTR_Disable(3);
	__ISB();
	return (ARM_PMU_Get_EVCNTR(1) << 16 |
	    (ARM_PMU_Get_EVCNTR(0) & 0xffff));
}

/*
 * That the counters see a refill of the data cache, and not a hit: one word
 * of MRAM, which is cached, read after its line is dropped, then again.
 * MRAM is read-only to the core, so the line dropped is never a changed one.
 */
static void
check_refill(void)
{
	volatile uint32_t *word = (volatile uint32_t *)0x80000000u;

	SCB_InvalidateDCache_by_Addr(word, sizeof(*word));
	events_start(ARM_PMU_L1D_CACHE_REFILL);
	(void)*word;
	if (events_stop() == 0)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "a refill went uncounted");
	events_start(ARM_PMU_L1D_CACHE_REFILL);
	(void)*word;
	if (events_stop() != 0)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "a hit was counted as a refill");
}

#if defined(SMLM_ALIF_HP_CASE_programs)

const char *
smlm_measure_event_name(size_t event)
{
	return (event < sizeof(events) / sizeof(events[0]) ?
	    events[event].name : NULL);
}

void
smlm_measure_event_start(size_t event)
{
	events_start(events[event].event);
}

uint32_t
smlm_measure_event_stop(void)
{
	return (events_stop());
}

static void
run_case(void)
{
	events_init();
	check_refill();
	smlm_measure_run_programs();
}

#else

/* name, a figure's; its events are named after it. */
static void
measure_events(const char *name, const uint8_t code[], bool by_block)
{
	const smlm_code_t *admitted = smlm_measure_loop_admit(code, by_block);

	for (size_t e = 0; e < sizeof(events) / sizeof(events[0]); e++) {
		smlm_measure_figure_t figure = { 0 };
		char full[64];
		size_t length = 0;

		for (int i = 0; i < SMLM_MEASURE_LOOP_CALLS; i++) {
			smlm_process_t *process =
			    smlm_measure_loop_start(admitted);
			smlm_call_t call;

			events_start(events[e].event);
			call = smlm_interpret(process,
			    smlm_fuel(SMLM_MEASURE_LOOP_FUEL), &smlm_unstopped);
			smlm_measure_sample(&figure, events_stop());
			smlm_measure_loop_check(call);
		}
		for (const char *c = name; *c != '\0'; c++)
			full[length++] = *c;
		full[length++] = '_';
		for (const char *c = events[e].name; *c != '\0'; c++)
			full[length++] = *c;
		full[length] = '\0';
		smlm_measure_write_figure(full, "events",
		    SMLM_MEASURE_LOOP_DISPATCHES, &figure);
	}
}

static void
measure_placement(const char *step, const char *block, const uint8_t code[])
{
	smlm_measure_loop(step, code, false);
	measure_events(step, code, false);
	smlm_measure_loop(block, code, true);
	measure_events(block, code, true);
}

/* The program's bytes in the load image startup copied to DTCM. */
static const uint8_t *
loaded_from(const uint8_t *code)
{
	extern uint8_t smlm_alif_hp_data_load[], smlm_alif_hp_data_start[];
	const uint8_t *itcm = smlm_alif_hp_data_load +
	    (code - smlm_alif_hp_data_start);

	for (size_t i = 0; i < SMLM_MEASURE_LOOP_BYTES; i++)
		if (itcm[i] != code[i])
			smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
			    "the load image holds another program");
	return (itcm);
}

static void
run_case(void)
{
	const uint8_t *dtcm = smlm_measure_loop_code();

	smlm_measure_check_mark();
	events_init();
	check_refill();
	measure_placement("step_charged_itcm", "block_charged_itcm",
	    loaded_from(dtcm));
	measure_placement("step_charged_dtcm", "block_charged_dtcm", dtcm);
	smlm_measure_loop_stacks();
}

#endif

#else
#error "no SMLM_ALIF_HP_CASE_ for this build"
#endif

void
smlm_alif_hp_firmware(void)
{
	uint32_t caches = SCB_CCR_IC_Msk | SCB_CCR_DC_Msk;

	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	__enable_irq();
	smlm_measure_cycles_start();
	smlm_alif_hp_test_word(&run, "ccr", SCB->CCR);
	if ((SCB->CCR & caches) != caches)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "a cache is off");
	run_case();
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}
