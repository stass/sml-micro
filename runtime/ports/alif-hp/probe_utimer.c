/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The universal timer probe: a bring-up firmware, never shipped, that
 * asks the board what one channel of the universal timer does as the
 * clock's counter and compare, and leaves the answers in a record in
 * DTCM, which a debugger saves after a halt.  It runs channel 0 (the
 * manual's 12.2.6) upward over its whole 32-bit range, with compare A
 * enabled, buffering off, its driver off, and every event masked but
 * compare A's.  The channel's eight requests reach the HP as lines 377 to
 * 384 (Table 12-10).  In order, it records:
 *
 *   1. that the counter counts: two readings with core cycles between;
 *   2. the rate: core cycles across 2^24 ticks;
 *   3. which request carries compare A: the pending state of the eight
 *      lines, all disabled at the NVIC, once a compare ahead has passed;
 *      then whether a pending state cleared at the NVIC alone comes back
 *      (the line still high) and whether it stays cleared once the
 *      event's bit has been written (the line lowered);
 *   4. the interrupt: a compare ahead, the line enabled, and the count
 *      the handler read;
 *   5. the sleep: a compare 2^24 ticks ahead set before WFI with
 *      interrupts masked, the count before and after WFI, and whether the
 *      interrupt followed;
 *   6. the compare's effect: compares written at distances from 256 ticks
 *      ahead to one behind the count, each with the reading issued just
 *      after the write, whether its event came, and the readings on
 *      either side of the first pending state;
 *   7. after 2^30 ticks, long enough for the debugger that started the
 *      probe to have ended its session, the sleep again.
 *
 * Every wait but WFI is bounded, by the core's cycle counter or, once
 * the channel is known to count, by its count.  A compare that never
 * wakes the core leaves it in WFI, and the phase marker names which
 * sleep it was; otherwise the record ends with its last phase marker.  The channel is left counting and the end loop
 * keeps the cycle counter on, so a debugger can time both against the
 * host's clock while the core runs.
 */

#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"

/* The global block, a layout the manual fixes (Table 12-15). */
typedef struct {
	volatile uint32_t	cntr_start;
	volatile uint32_t	cntr_stop;
	volatile uint32_t	cntr_clear;
	volatile const uint32_t	cntr_running;
	volatile uint32_t	driver_oen;
	uint32_t		reserved[3];
	volatile uint32_t	clock_enable;
} probe_global_t;

static_assert(offsetof(probe_global_t, clock_enable) == 0x20,
    "UTIMER_GLB_CLOCK_ENABLE");

/*
 * One channel's registers that the probe uses, at their offsets in the
 * channel's block (Table 12-15); the gaps are registers it leaves alone.
 */
typedef struct {
	uint32_t		gap0;
	volatile uint32_t	start_1_src;
	uint32_t		gap1;
	volatile uint32_t	stop_1_src;
	uint32_t		gap2;
	volatile uint32_t	clear_1_src;
	uint32_t		gap3[26];
	volatile uint32_t	cntr_ctrl;
	uint32_t		gap4[2];
	volatile uint32_t	compare_ctrl_a;
	volatile uint32_t	compare_ctrl_b;
	volatile uint32_t	buf_op_ctrl;
	uint32_t		gap5[2];
	volatile uint32_t	cntr;
	volatile uint32_t	cntr_ptr;
	uint32_t		gap6[10];
	volatile uint32_t	compare_a;
	uint32_t		gap7[15];
	volatile const uint32_t	chan_ctrl;
	volatile uint32_t	chan_status;
	volatile uint32_t	chan_interrupt;
	volatile uint32_t	chan_interrupt_mask;
} probe_channel_t;

static_assert(offsetof(probe_channel_t, start_1_src) == 0x04, "START_1_SRC");
static_assert(offsetof(probe_channel_t, clear_1_src) == 0x14, "CLEAR_1_SRC");
static_assert(offsetof(probe_channel_t, cntr_ctrl) == 0x80, "CNTR_CTRL");
static_assert(offsetof(probe_channel_t, buf_op_ctrl) == 0x94, "BUF_OP_CTRL");
static_assert(offsetof(probe_channel_t, cntr) == 0xa0, "CNTR");
static_assert(offsetof(probe_channel_t, compare_a) == 0xd0, "COMPARE_A");
static_assert(offsetof(probe_channel_t, chan_interrupt) == 0x118,
    "CHAN_INTERRUPT");

#define	PROBE_GLOBAL	((probe_global_t *)(uintptr_t)0x48000000u)
#define	PROBE_CHANNEL	((probe_channel_t *)(uintptr_t)0x48001000u)
#define	PROBE_CHANNEL_BIT	(1u << 0)
#define	PROBE_FIRST_LINE	377
#define	PROBE_LINES		8

/* The fields the probe sets (12.2.6.3.8, .26, .29, .54). */
#define	PROBE_PGM_EN		(1u << 31)	/* *_1_SRC: programmatic */
#define	PROBE_CNTR_EN		(1u << 0)	/* CNTR_CTRL: up, sawtooth */
#define	PROBE_COMPARE_EN	(1u << 11)	/* COMPARE_CTRL_A */
#define	PROBE_EVENT_A		(1u << 0)	/* CHAN_INTERRUPT: compare A */
#define	PROBE_EVENTS		0xffu

/* Bounds of every wait, in core cycles: far past what a step needs. */
#define	PROBE_WAIT_CYCLES	400000000u
#define	PROBE_TRIAL_TICKS	(1u << 20)
#define	PROBE_REST_TICKS	(1u << 30)
#define	PROBE_RATE_TICKS	(1u << 24)
#define	PROBE_AHEAD_TICKS	100000u
#define	PROBE_BEHIND_TICKS	(1u << 31)

/* The phase markers: "UTM" and the number of the last phase finished. */
#define	PROBE_PHASE(n)		(0x55544d00u | (n))
#define	PROBE_FAULTED		0x46415554u	/* "FAUT" */

#define	PROBE_DISTANCES		18
#define	PROBE_REPEATS		8

static const int32_t probe_distances[PROBE_DISTANCES] = {
	256, 128, 96, 80, 72, 68, 64, 60, 56, 52, 48, 44, 40, 36, 32, 8, 0,
	-1,
};

/* One write of the compare at a distance from the count read before it. */
typedef struct {
	uint32_t	target;		/* the compare written */
	uint32_t	before;		/* the count read before the write */
	uint32_t	after;		/* the count read just after the write */
	uint32_t	last_unmet;	/* the count read before the first pending */
	uint32_t	first_met;	/* the count read after the first pending */
	int32_t		distance;	/* target - before */
	uint32_t	fired;		/* 1 when the line became pending */
	uint32_t	span_cycles;	/* core cycles from "before" to "after" */
} probe_trial_t;

/* One sleep: a compare ahead, WFI with interrupts masked. */
typedef struct {
	uint32_t	compare;
	uint32_t	before;		/* the count read just before WFI */
	uint32_t	after;		/* the count read just after WFI */
	uint32_t	cycles;		/* core cycles across WFI */
	uint32_t	pending;	/* the line pending after WFI */
	uint32_t	taken;		/* interrupts taken once unmasked */
} probe_sleep_t;

typedef struct {
	uint32_t	phase;
	uint32_t	ipsr;		/* the exception that faulted, if any */
	uint32_t	count[2];
	uint32_t	count_cycles;
	uint32_t	counting;
	uint32_t	running;	/* CNTR_CTRL, then GLB_CNTR_RUNNING */
	uint32_t	glb_running;
	uint32_t	rate_ticks;
	uint32_t	rate_cycles;
	/* Which request: the eight lines' pending bits, low bit line 377. */
	uint32_t	lines_pending;
	uint32_t	lines_count;	/* the count read after they pended */
	uint32_t	lines_compare;
	uint32_t	event_read;	/* CHAN_INTERRUPT as a read returns it */
	uint32_t	repended;	/* pending after an NVIC clear alone */
	uint32_t	cleared;	/* pending after the event's bit was written */
	uint32_t	irq_taken;
	uint32_t	irq_compare;
	uint32_t	irq_count;
	uint32_t	irq_waited;
	probe_sleep_t	sleep[2];
	uint32_t	end_cycles;	/* the end loop's last cycle reading */
	probe_trial_t	trial[PROBE_DISTANCES * PROBE_REPEATS];
} probe_record_t;

/* The record, which the debugger finds by its symbol in the ELF. */
[[gnu::used]] static volatile probe_record_t smlm_alif_hp_probe_utimer;

static void	probe_fault(void);
static void	probe_timer_handler(void);

typedef void (*probe_vector_t)(void);

/*
 * The probe's own vector table, in DTCM, which VTOR names once startup
 * has run: the system exceptions record and wait, and compare A's line
 * has its handler.  No line above the channel's is enabled, so the table
 * ends there.
 */
#define	PROBE_VECTORS		(16 + PROBE_FIRST_LINE + PROBE_LINES)
alignas(2048) static const probe_vector_t probe_vectors[PROBE_VECTORS] = {
	[2] = probe_fault, [3] = probe_fault, [4] = probe_fault,
	[5] = probe_fault, [6] = probe_fault, [7] = probe_fault,
	[11] = probe_fault, [12] = probe_fault, [14] = probe_fault,
	[15] = probe_fault,
	[16 + PROBE_FIRST_LINE] = probe_timer_handler,
};

/*
 * The core's cycle counter, turned on again at every reading: a debugger
 * that ends its session while the probe runs turns the trace enable off,
 * and with it the counter.
 */
static uint32_t
cycles(void)
{
	DCB->DEMCR |= DCB_DEMCR_TRCENA_Msk;
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
	return (DWT->CYCCNT);
}

/* The eight lines' pending bits, with line 377 as bit 0. */
static uint32_t
lines_pending(void)
{
	uint32_t word = PROBE_FIRST_LINE / 32, shift = PROBE_FIRST_LINE % 32;
	uint64_t bits = (uint64_t)NVIC->ISPR[word + 1] << 32 | NVIC->ISPR[word];

	return ((uint32_t)(bits >> shift) & ((1u << PROBE_LINES) - 1));
}

static bool
line_pending(void)
{
	return (NVIC_GetPendingIRQ((IRQn_Type)PROBE_FIRST_LINE) != 0);
}

/* The event's bit written, then the NVIC's pending state cleared. */
static void
event_clear(void)
{
	PROBE_CHANNEL->chan_interrupt = PROBE_EVENT_A;
	__DSB();
	NVIC_ClearPendingIRQ((IRQn_Type)PROBE_FIRST_LINE);
}

static void
probe_fault(void)
{
	smlm_alif_hp_probe_utimer.ipsr = __get_IPSR();
	smlm_alif_hp_probe_utimer.phase = PROBE_FAULTED;
	for (;;)
		;
}

static void
probe_timer_handler(void)
{
	smlm_alif_hp_probe_utimer.irq_count = PROBE_CHANNEL->cntr;
	PROBE_CHANNEL->chan_interrupt = PROBE_EVENT_A;
	smlm_alif_hp_probe_utimer.irq_taken++;
	__DSB();
}

static void
channel_start(void)
{
	PROBE_GLOBAL->clock_enable |= PROBE_CHANNEL_BIT;
	PROBE_CHANNEL->start_1_src = PROBE_PGM_EN;
	PROBE_CHANNEL->stop_1_src = PROBE_PGM_EN;
	PROBE_CHANNEL->clear_1_src = PROBE_PGM_EN;
	PROBE_CHANNEL->buf_op_ctrl = 0;
	PROBE_CHANNEL->compare_ctrl_a = PROBE_COMPARE_EN;
	PROBE_CHANNEL->compare_ctrl_b = 0;
	PROBE_CHANNEL->cntr_ptr = UINT32_MAX;
	PROBE_CHANNEL->compare_a = PROBE_BEHIND_TICKS;
	PROBE_CHANNEL->chan_interrupt_mask = PROBE_EVENTS & ~PROBE_EVENT_A;
	PROBE_CHANNEL->chan_interrupt = PROBE_EVENTS;
	PROBE_CHANNEL->cntr_ctrl = PROBE_CNTR_EN;
	PROBE_GLOBAL->cntr_clear = PROBE_CHANNEL_BIT;
	PROBE_GLOBAL->cntr_start = PROBE_CHANNEL_BIT;
	__DSB();
}

static void
probe_count(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_utimer;
	uint32_t c0;

	c0 = cycles();
	r->count[0] = PROBE_CHANNEL->cntr;
	while (cycles() - c0 < 4000u)
		;
	r->count[1] = PROBE_CHANNEL->cntr;
	r->count_cycles = cycles() - c0;
	r->running = PROBE_CHANNEL->cntr_ctrl;
	r->glb_running = PROBE_GLOBAL->cntr_running;
	r->counting = r->count[1] != r->count[0];
}

static void
probe_rate(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_utimer;
	uint32_t start, now, c0;

	start = PROBE_CHANNEL->cntr;
	c0 = cycles();
	do
		now = PROBE_CHANNEL->cntr;
	while (now - start < PROBE_RATE_TICKS &&
	    cycles() - c0 < PROBE_WAIT_CYCLES);
	r->rate_cycles = cycles() - c0;
	r->rate_ticks = now - start;
}

static void
probe_lines(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_utimer;
	uint32_t c0;

	event_clear();
	r->lines_compare = PROBE_CHANNEL->cntr + PROBE_AHEAD_TICKS;
	PROBE_CHANNEL->compare_a = r->lines_compare;
	c0 = cycles();
	while (lines_pending() == 0 && cycles() - c0 < PROBE_WAIT_CYCLES)
		;
	r->lines_count = PROBE_CHANNEL->cntr;
	r->lines_pending = lines_pending();
	r->event_read = PROBE_CHANNEL->chan_interrupt;
	NVIC_ClearPendingIRQ((IRQn_Type)PROBE_FIRST_LINE);
	__DSB();
	__ISB();
	r->repended = line_pending();
	event_clear();
	__DSB();
	__ISB();
	r->cleared = line_pending();
}

static void
probe_interrupt(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_utimer;
	uint32_t c0;

	event_clear();
	NVIC_EnableIRQ((IRQn_Type)PROBE_FIRST_LINE);
	r->irq_compare = PROBE_CHANNEL->cntr + PROBE_AHEAD_TICKS;
	PROBE_CHANNEL->compare_a = r->irq_compare;
	c0 = cycles();
	__enable_irq();
	while (r->irq_taken == 0 && cycles() - c0 < PROBE_WAIT_CYCLES)
		;
	__disable_irq();
	r->irq_waited = cycles() - c0;
}

static void
probe_sleep(volatile probe_sleep_t *s)
{
	uint32_t c0, taken;

	taken = smlm_alif_hp_probe_utimer.irq_taken;
	event_clear();
	s->compare = PROBE_CHANNEL->cntr + PROBE_RATE_TICKS;
	PROBE_CHANNEL->compare_a = s->compare;
	__DSB();
	s->before = PROBE_CHANNEL->cntr;
	c0 = cycles();
	__WFI();
	s->cycles = cycles() - c0;
	s->after = PROBE_CHANNEL->cntr;
	s->pending = line_pending();
	__enable_irq();
	__ISB();
	__disable_irq();
	s->taken = smlm_alif_hp_probe_utimer.irq_taken - taken;
}

static void
probe_rest(void)
{
	uint32_t start = PROBE_CHANNEL->cntr;

	while (PROBE_CHANNEL->cntr - start < PROBE_REST_TICKS)
		;
}

static void
probe_trial(volatile probe_trial_t *t, int32_t distance)
{
	uint32_t before, after, seen, c0;
	bool fired;

	PROBE_CHANNEL->compare_a = PROBE_CHANNEL->cntr - PROBE_BEHIND_TICKS;
	event_clear();
	c0 = cycles();
	before = PROBE_CHANNEL->cntr;
	PROBE_CHANNEL->compare_a = before + (uint32_t)distance;
	after = PROBE_CHANNEL->cntr;
	t->span_cycles = cycles() - c0;
	do {
		seen = PROBE_CHANNEL->cntr;
		fired = line_pending();
	} while (!fired && seen - before < PROBE_TRIAL_TICKS);
	t->first_met = PROBE_CHANNEL->cntr;
	t->last_unmet = seen;
	t->target = before + (uint32_t)distance;
	t->before = before;
	t->after = after;
	t->distance = distance;
	t->fired = fired;
}

void
smlm_alif_hp_firmware(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_utimer;

	SCB->VTOR = (uint32_t)(uintptr_t)probe_vectors;
	DCB->DEMCR |= DCB_DEMCR_TRCENA_Msk;
	DWT->CYCCNT = 0;
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
	__DSB();
	__ISB();

	channel_start();
	probe_count();
	r->phase = PROBE_PHASE(1);
	if (r->counting) {
		probe_rate();
		r->phase = PROBE_PHASE(2);
		probe_lines();
		r->phase = PROBE_PHASE(3);
		probe_interrupt();
		r->phase = PROBE_PHASE(4);
		probe_sleep(&r->sleep[0]);
		r->phase = PROBE_PHASE(5);
		for (uint32_t d = 0; d < PROBE_DISTANCES; d++)
			for (uint32_t k = 0; k < PROBE_REPEATS; k++)
				probe_trial(&r->trial[d * PROBE_REPEATS + k],
				    probe_distances[d]);
		r->phase = PROBE_PHASE(6);
		probe_rest();
		probe_sleep(&r->sleep[1]);
		NVIC_DisableIRQ((IRQn_Type)PROBE_FIRST_LINE);
	}
	r->phase = PROBE_PHASE(7);
	for (;;)
		r->end_cycles = cycles();
}
