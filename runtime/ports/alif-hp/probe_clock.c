/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The clock probe: a bring-up firmware, never shipped, that asks the
 * board what the clock is built on and leaves the answers in a record in
 * DTCM, which a debugger saves after a halt.  It uses the system counter
 * as one timer module of REFCLK_TMR sees it (REFCLK_CNT_BASE0, the
 * manual's 12.5.7) and that module's interrupt line to the HP, line 67
 * (Table 12-28).  In order, it records:
 *
 *   1. the module's view: the frequency register, two readings of the
 *      count with the core's cycles between them, and the same count read
 *      through the counter's read-only block (CNT_READ);
 *   2. the rate: core cycles across a tenth of a second of ticks;
 *   3. the interrupt: a compare a millisecond ahead, unmasked, and the
 *      handler's reading of the count and of the module's status;
 *   4. the sleep: the same compare set before WFI with interrupts masked,
 *      the count before and after WFI, and whether the interrupt followed;
 *   5. the compare's effect: a compare written at distances from 64 ticks
 *      ahead to 8 behind the count, each with the reading issued just
 *      after the write, the status read after that, and the readings on
 *      either side of the status read that first shows the condition met;
 *   6. the write's delay: how many status reads after one write of the
 *      compare's high word still show the status the write replaced,
 *      from met to unmet and back;
 *   7. after three seconds with no debugger needed, the sleep again.
 *
 * Every wait is bounded by the core's cycle counter, and a step that
 * needs a counting counter is skipped when it does not count, so the
 * record always ends with its phase marker and a debugger never finds
 * the core stuck in a wait of the probe's own.
 */

#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"

/*
 * One timer module's register block, a layout the manual fixes (Table
 * 12-36): the physical and virtual counts, the frequency, the virtual
 * offset, then the physical and virtual timers.
 */
typedef struct {
	volatile const uint32_t	pct_lo;
	volatile const uint32_t	pct_hi;
	volatile const uint32_t	vct_lo;
	volatile const uint32_t	vct_hi;
	volatile const uint32_t	frq;
	uint32_t		reserved;
	volatile const uint32_t	voff_lo;
	volatile const uint32_t	voff_hi;
	volatile uint32_t	cval_lo;
	volatile uint32_t	cval_hi;
	volatile uint32_t	tval;
	volatile uint32_t	ctl;
} probe_timer_t;

static_assert(offsetof(probe_timer_t, frq) == 0x10, "RD_CNTFRQ");
static_assert(offsetof(probe_timer_t, cval_lo) == 0x20, "CNTP_CVAL_LO");
static_assert(offsetof(probe_timer_t, ctl) == 0x2c, "CNTP_CTL");

/* The counter's read-only copy of its count (Table 12-32). */
typedef struct {
	volatile const uint32_t	cvl;
	volatile const uint32_t	cvh;
} probe_count_read_t;

#define	PROBE_TIMER	((probe_timer_t *)(uintptr_t)0x1a230000u)
#define	PROBE_COUNT_READ	((probe_count_read_t *)(uintptr_t)0x1a210000u)
#define	PROBE_TIMER_IDS	(*(volatile const uint32_t *)(uintptr_t)0x1a220008u)
#define	PROBE_TIMER_LINE	67

/* CNTP_CTL's fields (the manual, 12.5.7.3.11). */
#define	PROBE_CTL_ENABLE	(1u << 0)
#define	PROBE_CTL_IMASK		(1u << 1)
#define	PROBE_CTL_ISTATUS	(1u << 2)

/* A compare this far ahead is never reached while the probe runs. */
#define	PROBE_FAR_TICKS		(1ull << 40)

/* Bounds of every wait, in core cycles: far past what a step needs. */
#define	PROBE_WAIT_CYCLES	400000000u
#define	PROBE_REST_SECONDS	3u

/* The phase markers: "CLK" and the number of the last phase finished. */
#define	PROBE_PHASE(n)		(0x434c4b00u | (n))
#define	PROBE_FAULTED		0x46415554u	/* "FAUT" */

#define	PROBE_DISTANCES		11
#define	PROBE_REPEATS		4
#define	PROBE_DELAY_TRIALS	8
#define	PROBE_STALE_READS	64

static const int32_t probe_distances[PROBE_DISTANCES] = {
	64, 32, 16, 8, 4, 3, 2, 1, 0, -1, -8,
};

/* One write of the compare at a distance from the count read before it. */
typedef struct {
	uint64_t	target;		/* the compare written */
	uint64_t	before;		/* the count read before the write */
	uint64_t	after;		/* the count read just after the write */
	uint64_t	last_unmet;	/* the count read before the first met status */
	uint64_t	first_met;	/* the count read after the first met status */
	int32_t		distance;	/* target - before */
	uint32_t	status_after;	/* CNTP_CTL read after "after" */
	uint32_t	polls;		/* status reads until met; 0 when never */
	uint32_t	span_cycles;	/* core cycles from "before" to "after" */
} probe_trial_t;

/* One sleep: a compare ahead, WFI with interrupts masked. */
typedef struct {
	uint64_t	compare;
	uint64_t	before;		/* the count read just before WFI */
	uint64_t	after;		/* the count read just after WFI */
	uint32_t	cycles;		/* core cycles across WFI */
	uint32_t	pending;	/* the line pending after WFI */
	uint32_t	taken;		/* interrupts taken once unmasked */
	uint32_t	skipped;	/* 1 when the counter did not count */
} probe_sleep_t;

typedef struct {
	uint32_t	phase;
	uint32_t	ipsr;		/* the exception that faulted, if any */
	uint32_t	frq;
	uint32_t	timer_ids;	/* CNTTIDR */
	uint64_t	count[2];
	uint64_t	read_count;	/* through CNT_READ, after count[1] */
	uint32_t	count_cycles;	/* core cycles from count[0] to count[1] */
	uint32_t	counting;	/* 1 when count[1] > count[0] */
	uint64_t	rate_ticks;
	uint32_t	rate_cycles;
	uint32_t	irq_taken;
	uint64_t	irq_compare;
	uint64_t	irq_count;	/* the count the handler read */
	uint32_t	irq_status;	/* CNTP_CTL the handler read */
	uint32_t	irq_waited;	/* core cycles until the handler ran */
	probe_sleep_t	sleep[2];
	probe_trial_t	trial[PROBE_DISTANCES * PROBE_REPEATS];
	/* Status reads still showing the old status after a write: */
	uint32_t	stale_unmet[PROBE_DELAY_TRIALS];  /* past to far ahead */
	uint32_t	stale_met[PROBE_DELAY_TRIALS];    /* far ahead to past */
} probe_record_t;

/* The record, which the debugger finds by its symbol in the ELF. */
[[gnu::used]] static volatile probe_record_t smlm_alif_hp_probe_clock;

static void	probe_fault(void);
static void	probe_timer_handler(void);

typedef void (*probe_vector_t)(void);

/*
 * The probe's own vector table, in DTCM, which VTOR names once startup
 * has run: the system exceptions record and wait, and the timer's line
 * has its handler.  No other line is enabled, so the table ends there;
 * it is aligned as a table of all 480 lines must be.
 */
#define	PROBE_VECTORS		(16 + PROBE_TIMER_LINE + 1)
alignas(2048) static const probe_vector_t probe_vectors[PROBE_VECTORS] = {
	[2] = probe_fault, [3] = probe_fault, [4] = probe_fault,
	[5] = probe_fault, [6] = probe_fault, [7] = probe_fault,
	[11] = probe_fault, [12] = probe_fault, [14] = probe_fault,
	[15] = probe_fault,
	[16 + PROBE_TIMER_LINE] = probe_timer_handler,
};

static uint64_t
count_now(void)
{
	uint32_t hi, lo;

	do {
		hi = PROBE_TIMER->pct_hi;
		lo = PROBE_TIMER->pct_lo;
	} while (hi != PROBE_TIMER->pct_hi);
	return ((uint64_t)hi << 32 | lo);
}

static uint64_t
count_read_block(void)
{
	uint32_t hi, lo;

	do {
		hi = PROBE_COUNT_READ->cvh;
		lo = PROBE_COUNT_READ->cvl;
	} while (hi != PROBE_COUNT_READ->cvh);
	return ((uint64_t)hi << 32 | lo);
}

/* The high word first, so the write that completes the compare is the low. */
static void
compare_write(uint64_t at)
{
	PROBE_TIMER->cval_hi = (uint32_t)(at >> 32);
	PROBE_TIMER->cval_lo = (uint32_t)at;
}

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

static void
probe_fault(void)
{
	smlm_alif_hp_probe_clock.ipsr = __get_IPSR();
	smlm_alif_hp_probe_clock.phase = PROBE_FAULTED;
	for (;;)
		;
}

/* Reads the count and the status, then masks the line, which lowers it. */
static void
probe_timer_handler(void)
{
	smlm_alif_hp_probe_clock.irq_count = count_now();
	smlm_alif_hp_probe_clock.irq_status = PROBE_TIMER->ctl;
	PROBE_TIMER->ctl = PROBE_CTL_ENABLE | PROBE_CTL_IMASK;
	smlm_alif_hp_probe_clock.irq_taken++;
	__DSB();
}

static void
probe_view(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_clock;
	uint32_t c0;

	r->frq = PROBE_TIMER->frq;
	r->timer_ids = PROBE_TIMER_IDS;
	c0 = cycles();
	r->count[0] = count_now();
	while (cycles() - c0 < 4000u)
		;
	r->count[1] = count_now();
	r->count_cycles = cycles() - c0;
	r->read_count = count_read_block();
	r->counting = r->count[1] > r->count[0];
}

static void
probe_rate(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_clock;
	uint64_t start, now;
	uint32_t c0;

	start = count_now();
	c0 = cycles();
	do
		now = count_now();
	while (now - start < r->frq / 10 && cycles() - c0 < PROBE_WAIT_CYCLES);
	r->rate_cycles = cycles() - c0;
	r->rate_ticks = now - start;
}

static void
probe_interrupt(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_clock;
	uint32_t c0;

	r->irq_compare = count_now() + r->frq / 1000;
	compare_write(r->irq_compare);
	c0 = cycles();
	PROBE_TIMER->ctl = PROBE_CTL_ENABLE;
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

	if (!smlm_alif_hp_probe_clock.counting) {
		s->skipped = 1;
		return;
	}
	taken = smlm_alif_hp_probe_clock.irq_taken;
	s->compare = count_now() + smlm_alif_hp_probe_clock.frq / 10;
	compare_write(s->compare);
	PROBE_TIMER->ctl = PROBE_CTL_ENABLE;
	__DSB();
	s->before = count_now();
	c0 = cycles();
	__WFI();
	s->cycles = cycles() - c0;
	s->after = count_now();
	s->pending = NVIC_GetPendingIRQ((IRQn_Type)PROBE_TIMER_LINE);
	__enable_irq();
	__ISB();
	__disable_irq();
	s->taken = smlm_alif_hp_probe_clock.irq_taken - taken;
}

static void
probe_trial(volatile probe_trial_t *t, int32_t distance)
{
	uint64_t before, after, seen;
	uint32_t c0, polls, status;

	compare_write(count_now() + PROBE_FAR_TICKS);
	c0 = cycles();
	before = count_now();
	compare_write(before + (uint64_t)(int64_t)distance);
	after = count_now();
	t->span_cycles = cycles() - c0;
	t->status_after = PROBE_TIMER->ctl;
	t->target = before + (uint64_t)(int64_t)distance;
	t->before = before;
	t->after = after;
	t->distance = distance;
	polls = 0;
	do {
		seen = count_now();
		status = PROBE_TIMER->ctl;
		polls++;
	} while ((status & PROBE_CTL_ISTATUS) == 0 &&
	    cycles() - c0 < PROBE_WAIT_CYCLES);
	t->last_unmet = seen;
	t->first_met = count_now();
	t->polls = (status & PROBE_CTL_ISTATUS) != 0 ? polls : 0;
}

/* Status reads, up to a bound, until the status is no longer "old". */
static uint32_t
stale_reads(uint32_t old)
{
	uint32_t n = 0;

	while (n < PROBE_STALE_READS &&
	    (PROBE_TIMER->ctl & PROBE_CTL_ISTATUS) == old)
		n++;
	return (n);
}

static void
probe_delay(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_clock;
	uint32_t far_hi = (uint32_t)((count_now() + PROBE_FAR_TICKS) >> 32);

	compare_write(0);
	for (uint32_t i = 0; i < PROBE_DELAY_TRIALS; i++) {
		PROBE_TIMER->cval_hi = far_hi;
		r->stale_unmet[i] = stale_reads(PROBE_CTL_ISTATUS);
		PROBE_TIMER->cval_hi = 0;
		r->stale_met[i] = stale_reads(0);
	}
}

static void
probe_rest(void)
{
	uint64_t start = count_now();

	if (!smlm_alif_hp_probe_clock.counting)
		return;
	while (count_now() - start <
	    (uint64_t)smlm_alif_hp_probe_clock.frq * PROBE_REST_SECONDS)
		;
}

void
smlm_alif_hp_firmware(void)
{
	volatile probe_record_t *r = &smlm_alif_hp_probe_clock;

	SCB->VTOR = (uint32_t)(uintptr_t)probe_vectors;
	DCB->DEMCR |= DCB_DEMCR_TRCENA_Msk;
	DWT->CYCCNT = 0;
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
	__DSB();
	__ISB();

	probe_view();
	r->phase = PROBE_PHASE(1);
	if (r->counting) {
		probe_rate();
		r->phase = PROBE_PHASE(2);
		PROBE_TIMER->ctl = PROBE_CTL_ENABLE | PROBE_CTL_IMASK;
		NVIC_ClearPendingIRQ((IRQn_Type)PROBE_TIMER_LINE);
		NVIC_EnableIRQ((IRQn_Type)PROBE_TIMER_LINE);
		probe_interrupt();
		r->phase = PROBE_PHASE(3);
		probe_sleep(&r->sleep[0]);
		r->phase = PROBE_PHASE(4);
		PROBE_TIMER->ctl = PROBE_CTL_ENABLE | PROBE_CTL_IMASK;
		for (uint32_t d = 0; d < PROBE_DISTANCES; d++)
			for (uint32_t k = 0; k < PROBE_REPEATS; k++)
				probe_trial(&r->trial[d * PROBE_REPEATS + k],
				    probe_distances[d]);
		r->phase = PROBE_PHASE(5);
		probe_delay();
		r->phase = PROBE_PHASE(6);
		probe_rest();
		probe_sleep(&r->sleep[1]);
		PROBE_TIMER->ctl = PROBE_CTL_ENABLE | PROBE_CTL_IMASK;
	}
	r->phase = PROBE_PHASE(7);
	for (;;)
		;
}
