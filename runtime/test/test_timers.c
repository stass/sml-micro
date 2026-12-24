/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The due times of the engine: their order and its cost through the module's
 * own interface (src/timers.h), against a search of every entry; and the source
 * of timers through the engine, in logical time, with deadlines that the test
 * arms where a step of a waiting process would.
 *
 * The processes wait in a receive, so one that a deadline wakes looks at its
 * ring, finds nothing and waits again, which costs the least of a step.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "exchange_samples.h"
#include "peers.h"
#include "period.h"
#include "scheduler.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_sched.h"
#include "smlm_timer_vectors.h"
#include "smlm_trace.h"
#include "smlmicro.h"
#include "ticks.h"
#include "timers.h"
#include "trace_reader.h"
#include "unit.h"

#ifdef SMLM_TIMERS_COUNTED
smlm_timers_work_t smlm_timers_work;
#endif

#define	COUNT(a)	(sizeof(a) / sizeof((a)[0]))

/* -------------------------------------------------------- the module */

#define	APPS_MAX	9u
#define	ENTRIES_MAX	70u

/* The due times of some apps, and the plain list that they must agree with. */
typedef struct {
	smlm_timers_t	 timers;
	uint8_t		*memory[APPS_MAX + 2];
	uint32_t	 apps;
	uint32_t	 counts[APPS_MAX];
	uint64_t	 due[APPS_MAX][ENTRIES_MAX];
} table_t;

static void
table_open(table_t *t, uint32_t apps, const uint32_t counts[])
{
	memset(t, 0, sizeof(*t));
	t->apps = apps;
	t->memory[0] = smlm_unit_alloc(apps * sizeof(smlm_due_times_t));
	t->memory[1] = smlm_unit_alloc(apps * SMLM_DUE_TIME_BYTES);
	t->timers.entries = (void *)t->memory[0];
	t->timers.firsts = smlm_due_times(t->memory[1], apps);
	for (uint32_t a = 0; a < apps; a++) {
		t->counts[a] = counts[a];
		t->memory[2 + a] = smlm_unit_alloc(counts[a] *
		    SMLM_DUE_TIME_BYTES + 1);
		t->timers.entries[a] = smlm_due_times(t->memory[2 + a],
		    counts[a]);
		for (uint32_t i = 0; i < counts[a]; i++)
			t->due[a][i] = SMLM_DUE_NEVER;
	}
}

static void
table_close(table_t *t)
{
	for (uint32_t i = 0; i < t->apps + 2; i++)
		free(t->memory[i]);
}

static void
table_set(table_t *t, uint32_t app, uint32_t number, uint64_t due)
{
	smlm_timers_set(&t->timers, app, number, due);
	t->due[app][number] = due;
}

/* Whether the first entry is the one that a search in order finds. */
static bool
agrees(const table_t *t)
{
	smlm_timer_entry_t first = { 0 }, got;
	uint64_t due = SMLM_DUE_NEVER;

	for (uint32_t a = 0; a < t->apps; a++)
		for (uint32_t i = 0; i < t->counts[a]; i++)
			if (t->due[a][i] < due) {
				due = t->due[a][i];
				first = (smlm_timer_entry_t){ .app = a,
				    .number = i };
			}
	if (smlm_timers_earliest(&t->timers) != due)
		return (false);
	if (due == SMLM_DUE_NEVER)
		return (true);
	got = smlm_timers_first(&t->timers);
	return (got.app == first.app && got.number == first.number);
}

/*
 * Every order of arming up to five entries of two apps, with due times of 1 to
 * 3, so that every pattern of equal ones occurs: the first entry after each
 * arming, and then after each is served.
 */
static void
test_every_order(smlm_unit_t *unit)
{
	static const uint32_t counts[] = { 2, 3 };
	table_t t;
	uint32_t orders = 0;

	table_open(&t, 2, counts);
	/* An order is the digits of a number: the entry armed at each place. */
	for (uint32_t order = 0; order < 5 * 5 * 5 * 5 * 5; order++) {
		uint32_t at[5], seen = 0;

		for (uint32_t i = 0, rest = order; i < 5; i++, rest /= 5) {
			at[i] = rest % 5;
			seen |= 1u << at[i];
		}
		if (seen != 31)
			continue;
		orders++;
		for (uint32_t dues = 0; dues < 243; dues++) {
			for (uint32_t i = 0, rest = dues; i < 5; i++, rest /= 3) {
				table_set(&t, at[i] >= 2, at[i] >= 2 ?
				    at[i] - 2 : at[i], 1 + rest % 3);
				SMLM_CHECK(unit, agrees(&t));
			}
			for (uint32_t i = 0; i < 5; i++) {
				smlm_timer_entry_t e =
				    smlm_timers_first(&t.timers);

				table_set(&t, e.app, e.number, SMLM_DUE_NEVER);
				SMLM_CHECK(unit, agrees(&t));
			}
			SMLM_CHECK(unit, smlm_timers_earliest(&t.timers) ==
			    SMLM_DUE_NEVER);
		}
	}
	SMLM_CHECK_EQ(unit, orders, 120);
	table_close(&t);
}

/* A xorshift generator: the same choices on every run. */
static uint32_t
next_random(uint64_t *state)
{
	*state ^= *state << 13;
	*state ^= *state >> 7;
	*state ^= *state << 17;
	return ((uint32_t)(*state >> 32));
}

/* Arming, replacing and removing at random, over apps of every size. */
static void
test_random(smlm_unit_t *unit)
{
	uint64_t state = 0x9e3779b97f4a7c15u;

	for (uint32_t apps = 1; apps <= APPS_MAX; apps++) {
		uint32_t counts[APPS_MAX], total = 0;
		table_t t;

		for (uint32_t a = 0; a < apps; a++) {
			counts[a] = next_random(&state) % (ENTRIES_MAX + 1);
			total += counts[a];
		}
		counts[0] += total == 0;
		table_open(&t, apps, counts);
		SMLM_CHECK(unit, agrees(&t));
		for (uint32_t i = 0; i < 4000; i++) {
			uint32_t a = next_random(&state) % apps;
			uint32_t kind = next_random(&state) % 4;

			if (counts[a] == 0)
				continue;
			table_set(&t, a, next_random(&state) % counts[a],
			    kind == 0 ? SMLM_DUE_NEVER :
			    kind == 1 ? next_random(&state) :
			    next_random(&state) % 16);
			SMLM_CHECK(unit, agrees(&t));
		}
		table_close(&t);
	}
}

/*
 * What spec/mailbox says a timer served late does: due at a clock value at or
 * past its due time, and again at the first of its due times that is later,
 * which is then the wake time.  And a receive with a deadline waits exactly
 * while its entry would not be due.
 */
static void
test_tables(smlm_unit_t *unit)
{
	static const uint32_t counts[] = { 3 };
	smlm_late_t late;
	table_t t;

	table_open(&t, 1, counts);
	for (size_t i = 0; i < COUNT(smlm_timer_late); i++) {
		const smlm_timer_late_t *row = &smlm_timer_late[i];

		table_set(&t, 0, 1, row->due);
		SMLM_CHECK(unit, smlm_timers_earliest(&t.timers) <= row->clock);
		table_set(&t, 0, 1, row->next);
		SMLM_CHECK(unit, smlm_timers_earliest(&t.timers) == row->next);
		SMLM_CHECK(unit, row->next > row->clock);
		late = smlm_late(row->clock, row->due, row->period);
		SMLM_CHECK(unit, late.count == row->count &&
		    late.next == row->next);
	}
	for (size_t i = 0; i < COUNT(smlm_timer_receive); i++) {
		const smlm_timer_receive_t *row = &smlm_timer_receive[i];

		if (row->head != 0)
			continue;
		table_set(&t, 0, 1, row->deadline);
		SMLM_CHECK(unit, (smlm_timers_earliest(&t.timers) >
		    row->clock) == (row->does == SMLM_TIMER_WAITS));
	}
	table_close(&t);
}

#ifdef SMLM_TIMERS_COUNTED
/* The least n with 2^n at or above count. */
static uint32_t
log2_up(uint32_t count)
{
	uint32_t n = 0;

	while ((uint64_t)1 << n < count)
		n++;
	return (n);
}

/*
 * The matches of an arming and of a removal: at most the logarithms of the
 * places of its app and of the app slots, that many for some place, none for an
 * entry that has the due time already, and the same whatever another app holds.
 */
static void
test_matches(smlm_unit_t *unit)
{
	for (uint32_t count = 1; count <= ENTRIES_MAX; count++)
		for (uint32_t other = 0; other <= ENTRIES_MAX;
		    other += ENTRIES_MAX) {
			const uint32_t counts[] = { other, count, 0 };
			const uint32_t bound = log2_up(count) + log2_up(3);
			uint32_t most = 0;
			table_t t;

			table_open(&t, 3, counts);
			for (uint32_t i = 0; i < other; i++)
				table_set(&t, 0, i, 3000 + i);
			for (uint32_t i = 0; i < 2 * count; i++) {
				uint64_t due = i < count ? 2000 - i :
				    SMLM_DUE_NEVER;

				smlm_timers_work.matches = 0;
				table_set(&t, 1, i % count, due);
				SMLM_CHECK(unit, smlm_timers_work.matches <= bound);
				if (smlm_timers_work.matches > most)
					most = smlm_timers_work.matches;
				smlm_timers_work.matches = 0;
				table_set(&t, 1, i % count, due);
				(void)smlm_timers_earliest(&t.timers);
				SMLM_CHECK_EQ(unit, smlm_timers_work.matches, 0);
			}
			SMLM_CHECK_EQ(unit, most, bound);
			table_close(&t);
		}
}
#endif

/* --------------------------------------------------------- the engine */

#define	IMAGE_MAX	4096
#define	SINK_BYTES	(1u << 20)
#define	GRANT		100000u
#define	TRANCHE		SMLM_SCHED_TIMER_TRANCHE
#define	WAIT_PRICE	1u
#define	PERIOD		1000u
#define	RECEIVERS	3u

#define	FUNCTION	SMLM_EXCHANGE_FUNCTION

/* The engine, the clock its port reads, and its trace. */
typedef struct {
	smlm_engine_t	*e;
	uint8_t		*normal, *image, *sink;
	size_t		 sink_bytes;
	uint64_t	 clock;
	uint32_t	 polled;	/* the fuel of the run at its last poll */
	uint32_t	 gap;		/* the most fuel between two polls */
} host_t;

static uint64_t
now(void *ctx)
{
	return (((host_t *)ctx)->clock);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static bool
take(void *ctx, const void *bytes, size_t count)
{
	host_t *h = ctx;

	if (count > SINK_BYTES - h->sink_bytes)
		abort();
	memcpy(h->sink + h->sink_bytes, bytes, count);
	h->sink_bytes += count;
	return (true);
}

static void
polled(void *ctx, uint32_t spent)
{
	host_t *h = ctx;

	if (spent > h->polled && spent - h->polled > h->gap)
		h->gap = spent - h->polled;
	h->polled = spent;
}

#define	RECEIVER(n) {							\
	.stack_bytes = 64, .heap_space_bytes = 512,			\
	.scratch_bytes = 128, SMLM_STARTS(n),				\
	.mailbox = SMLM_EXCHANGE_WORD + 1, .mailbox_bytes = 256,	\
	.registrations = 2 }

/* An app of RECEIVERS processes in two classes, two slots and then one. */
static const smlm_class_t receiver_classes[] = { RECEIVER(2), RECEIVER(1) };

/* Writes to code the program of receivers that each receive a word. */
static smlm_exchange_t
write_receivers(smlm_asm_t *code)
{
	static const uint32_t functions[] = { FUNCTION(0, 12) };

	smlm_op_recv(code, 0, SMLM_EXCHANGE_WORD);
	smlm_op_ret(code, 0, 1);
	return ((smlm_exchange_t){ code->bytes, smlm_asm_finish(code),
	    functions, 1, smlm_exchange_schemas, SMLM_EXCHANGE_SCHEMA_WORDS,
	    receiver_classes, COUNT(receiver_classes), NULL, 0 });
}

static const smlm_class_t exchange_classes[] = { RECEIVER(1),
	{ .entry = 1, .stack_bytes = 64, .heap_space_bytes = 512,
	    .scratch_bytes = 128, SMLM_STARTS(1) } };

/*
 * Writes to code and functions the program whose first process receives what
 * the second sends, and both return.
 */
static smlm_exchange_t
write_exchange(smlm_asm_t *code, uint32_t functions[2])
{
	smlm_label_t sender;

	smlm_op_recv(code, 0, SMLM_EXCHANGE_WORD);
	smlm_op_ret(code, 0, 1);
	sender = smlm_asm_here(code);
	smlm_op_sends(code, 1, 0, SMLM_EXCHANGE_WORD);
	smlm_op_ret(code, 0, 1);
	functions[0] = FUNCTION(0, 12);
	functions[1] = FUNCTION(smlm_asm_pc(code, sender), 12);
	return ((smlm_exchange_t){ code->bytes, smlm_asm_finish(code),
	    functions, 2, smlm_exchange_schemas, SMLM_EXCHANGE_SCHEMA_WORDS,
	    exchange_classes, COUNT(exchange_classes), NULL, 0 });
}

/* An engine of two apps of p, all of whose processes have run until idle. */
static void
host_open(smlm_unit_t *unit, host_t *h, const smlm_exchange_t *p,
    smlm_config_t cfg)
{
	const smlm_port_t port = { .ctx = h, .now = now, .alarm = alarm,
	    .trace = take, .poll = polled, .tick_hz = 1000000 };
	smlm_arena_t arena = { .memory_class = SMLM_MEMORY_NORMAL };
	smlm_image_t image;

	*h = (host_t){ .image = smlm_unit_alloc(IMAGE_MAX),
	    .sink = smlm_unit_alloc(SINK_BYTES) };
	cfg.apps = 2;
	cfg.normal_bytes = 1 << 18;
	SMLM_CHECK_EQ(unit, smlm_size_arenas(&arena, 1, &cfg), SMLM_OK);
	h->normal = smlm_unit_alloc(arena.bytes);
	arena.base = h->normal;
	SMLM_CHECK_EQ(unit, smlm_init(&h->e, &arena, 1, &cfg, &port), SMLM_OK);
	image = (smlm_image_t){ .bytes = h->image,
	    .size = smlm_exchange_image(p, SMLM_EXCHANGE_LIMIT, h->image,
	    IMAGE_MAX) };
	for (uint32_t a = 0; a < 2; a++)
		SMLM_CHECK_EQ(unit, smlm_load(h->e, &image, NULL, NULL),
		    SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(h->e), SMLM_OK);
}

static void
host_close(host_t *h)
{
	free(h->normal);
	free(h->image);
	free(h->sink);
}

/* Runs h at the clock value at, without a deadline of its own. */
static smlm_result_t
run_at(host_t *h, uint64_t at, uint32_t fuel)
{
	h->clock = at;
	h->polled = 0;
	return (smlm_run(h->e, fuel, SMLM_NEVER));
}

static void
arm(host_t *h, uint32_t app, uint32_t slot, uint64_t due)
{
	smlm_peers_arm_deadline(smlm_engine_peers(h->e, app), slot, due);
}

/* Whether the run did nothing, and says to come back at wake. */
static bool
idle(smlm_result_t r, uint64_t wake)
{
	return (r.reason == SMLM_RUN_IDLE && r.spent == 0 && r.wake == wake);
}

/* An engine whose receivers all wait. */
static void
waiting_open(smlm_unit_t *unit, host_t *h, smlm_config_t cfg)
{
	smlm_asm_t code = { .size = 0 };
	const smlm_exchange_t p = write_receivers(&code);
	smlm_result_t r;

	host_open(unit, h, &p, cfg);
	r = run_at(h, 0, GRANT);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.wake == SMLM_NEVER);
	h->gap = 0;
}

static uint64_t
required(void *ctx SMLM_UNUSED, const uint8_t *init SMLM_UNUSED)
{
	return (0);
}

/*
 * The count of the trace's tranche records, UINT32_MAX for one that is wrong;
 * each, as app * 100 + entry, goes to out while it holds fewer than most.
 */
static uint32_t
tranches(const host_t *h, uint32_t out[], uint32_t most)
{
	static const smlm_trace_limits_t limits = { .bytes = UINT64_MAX,
	    .records = UINT64_MAX, .memory = UINT64_MAX, .fuel = UINT64_MAX,
	    .loads = UINT64_MAX };
	static const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t), .required = required };
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	uint32_t n = 0;

	smlm_trace_reader_init(&r, SMLM_TRACE_MODE_TRACE, h->sink,
	    h->sink_bytes, &limits, &engine);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD) {
		const uint8_t *p = rec.payload;

		if (rec.kind != SMLM_TRACE_KIND_TRANCHE)
			continue;
		if (p[SMLM_TRACE_TRANCHE_KIND_OFFSET] !=
		    SMLM_TRACE_TRANCHE_KIND_ORDINARY ||
		    p[SMLM_TRACE_TRANCHE_COST_OFFSET] != TRANCHE)
			return (UINT32_MAX);
		if (n < most)
			out[n] = p[SMLM_TRACE_TRANCHE_ACCOUNT_OFFSET] * 100u +
			    p[SMLM_TRACE_TRANCHE_SUBJECT_OFFSET];
		n++;
	}
	return (n);
}

/*
 * The wake time is the first due time, whichever entry has it, and follows a
 * later arming and a removal; until then a run spends nothing, and at it the
 * process runs at once.
 */
static void
test_wake_time(smlm_unit_t *unit)
{
	const smlm_peers_t *peers;
	smlm_result_t r;
	host_t h;

	waiting_open(unit, &h, (smlm_config_t){ .queues = 3,
	    .queue_records = 4 });
	arm(&h, 1, 2, 100);
	SMLM_CHECK(unit, idle(run_at(&h, 0, GRANT), 100));
	arm(&h, 0, 1, 90);
	SMLM_CHECK(unit, idle(run_at(&h, 10, GRANT), 90));
	arm(&h, 0, 1, 120);
	SMLM_CHECK(unit, idle(run_at(&h, 10, GRANT), 100));
	peers = smlm_engine_peers(h.e, 1);
	smlm_peers_remove_deadline(peers, 2);
	SMLM_CHECK(unit, idle(run_at(&h, 100, GRANT), 120));
	SMLM_CHECK(unit, idle(run_at(&h, 119, GRANT), 120));
	r = run_at(&h, 120, GRANT);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, TRANCHE + WAIT_PRICE);
	SMLM_CHECK(unit, r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, idle(run_at(&h, 1000, GRANT), SMLM_NEVER));
	host_close(&h);
}

/*
 * One instant and three: the entries in the order of their due times, then of
 * the apps, then of the process slots, whatever the order of arming, each
 * charged to its own app, after a pause that made them all due.
 */
static void
test_order_and_accounts(smlm_unit_t *unit)
{
	/* A slot has two entries of registrations before its deadline. */
	static const uint32_t want[] = { 105, 2, 8, 102, 108, 5 };
	uint32_t got[COUNT(want)];
	smlm_result_t r;
	host_t h;

	waiting_open(unit, &h, (smlm_config_t){ 0 });
	arm(&h, 1, 2, 50);
	arm(&h, 0, 1, 60);
	arm(&h, 1, 0, 50);
	arm(&h, 0, 2, 50);
	arm(&h, 1, 1, 40);
	arm(&h, 0, 0, 50);
	r = run_at(&h, 1u << 30, GRANT);
	SMLM_CHECK_EQ(unit, r.spent, 6 * (TRANCHE + WAIT_PRICE));
	SMLM_CHECK(unit, r.wake == SMLM_NEVER);
	SMLM_CHECK_EQ(unit, tranches(&h, got, COUNT(got)), 6);
	SMLM_CHECK(unit, memcmp(got, want, sizeof(want)) == 0);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 3 * TRANCHE);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 1) == 3 * TRANCHE);

	arm(&h, 1, 0, (1u << 30) + 1);
	(void)run_at(&h, (1u << 30) + 1, GRANT);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 3 * TRANCHE);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 1) == 4 * TRANCHE);
	host_close(&h);
}

/*
 * Every grant, in both modes: the same tranches and the same fuel, at most a
 * window between two polls, and a tranche that the grant cannot pay asked for
 * by its price.
 */
static void
test_every_grant(smlm_unit_t *unit)
{
	for (uint32_t grant = 1; grant <= 50; grant++)
		for (uint32_t mode = 0; mode < 2; mode++) {
			uint32_t spent = 0, next = grant, got[6];
			smlm_result_t r;
			host_t h;

			waiting_open(unit, &h, (smlm_config_t){ .options =
			    mode != 0 ? SMLM_OPTION_SINGLE_STEP : 0 });
			for (uint32_t i = 0; i < 6; i++)
				arm(&h, i % 2, i / 2, 7);
			do {
				r = run_at(&h, 7, next);
				spent += r.spent;
				next = r.needed > grant ? r.needed : grant;
				SMLM_CHECK(unit, r.wake == (r.reason ==
				    SMLM_RUN_GRANT ? 0 : SMLM_NEVER));
			} while (r.reason == SMLM_RUN_GRANT && spent < GRANT);
			SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
			SMLM_CHECK_EQ(unit, spent, 6 * (TRANCHE + WAIT_PRICE));
			SMLM_CHECK_EQ(unit, tranches(&h, got, 6), 6);
			for (uint32_t i = 0; i < 6; i++)
				SMLM_CHECK_EQ(unit, got[i], i / 3 * 100 +
				    i % 3 * 3 + 2);
			SMLM_CHECK(unit, h.gap <= SMLM_ISA_POLL);
			host_close(&h);
		}
}

/*
 * The service cap: what a period's allowance pays, then nothing until the next
 * period, which is the wake time, however early the entries were due.
 */
static void
test_service_cap(smlm_unit_t *unit)
{
	smlm_result_t r;
	host_t h;

	waiting_open(unit, &h, (smlm_config_t){ .period = PERIOD,
	    .service_cap = SMLM_ISA_MAXSTEP });
	for (uint32_t i = 0; i < 6; i++)
		arm(&h, i % 2, i / 2, 7);
	r = run_at(&h, 20, GRANT);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	/* A turn holds at least MAXSTEP, so one of the period spends its cap. */
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) +
	    smlm_engine_served(h.e, 1) == SMLM_ISA_MAXSTEP);
	SMLM_CHECK(unit, r.wake == PERIOD);
	SMLM_CHECK(unit, idle(run_at(&h, PERIOD - 1, GRANT), PERIOD));
	r = run_at(&h, PERIOD, GRANT);
	SMLM_CHECK_EQ(unit, r.spent, 2 * (TRANCHE + WAIT_PRICE));
	SMLM_CHECK(unit, r.wake == SMLM_NEVER);
	host_close(&h);
}

/*
 * An entry that is due, and that the step of its process removes before the
 * source has its turn, as one that takes a message does: the source is no
 * longer ready, nothing is runnable, and the wake time is that of the next.
 */
static void
test_removed_when_due(smlm_unit_t *unit)
{
	const smlm_sched_rotation_t *sources;
	smlm_result_t r;
	host_t h;

	waiting_open(unit, &h, (smlm_config_t){ 0 });
	sources = &smlm_engine_scheduler(h.e)->service->sources;
	arm(&h, 0, 0, 50);
	arm(&h, 1, 1, 80);
	r = run_at(&h, 60, 0);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_GRANT && r.needed == TRANCHE &&
	    r.wake == 0 && sources->ready_count == 1);
	smlm_peers_remove_deadline(smlm_engine_peers(h.e, 0), 0);
	SMLM_CHECK_EQ(unit, sources->ready_count, 0);
	/* A turn of the source for nothing would stop the engine. */
	if (sources->ready_count == 0) {
		SMLM_CHECK(unit, idle(run_at(&h, 60, GRANT), 80));
		/* Armed again, and one of two that are due removed. */
		arm(&h, 0, 0, 90);
		r = run_at(&h, 95, 0);
		smlm_peers_remove_deadline(smlm_engine_peers(h.e, 0), 0);
		SMLM_CHECK_EQ(unit, sources->ready_count, 1);
		r = run_at(&h, 95, GRANT);
		SMLM_CHECK_EQ(unit, r.spent, TRANCHE + WAIT_PRICE);
		SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 0);
	}
	host_close(&h);
}

/*
 * The end of the engine's time: an entry past it is due at it and never served,
 * and a run there does nothing.
 */
static void
test_end_of_time(smlm_unit_t *unit)
{
	smlm_result_t r;
	host_t h;

	waiting_open(unit, &h, (smlm_config_t){ .period = 1u << 20,
	    .service_cap = SMLM_ISA_MAXSTEP });
	arm(&h, 0, 0, UINT64_MAX);
	arm(&h, 0, 1, SMLM_CLOCK_END - 2);
	SMLM_CHECK(unit, idle(run_at(&h, 5, GRANT), SMLM_CLOCK_END - 2));
	r = run_at(&h, SMLM_CLOCK_END - 2, GRANT);
	SMLM_CHECK_EQ(unit, r.spent, TRANCHE + WAIT_PRICE);
	SMLM_CHECK(unit, r.wake == SMLM_CLOCK_END);
	/* What waits for an allowance has a wake time no later than the end. */
	arm(&h, 0, 1, SMLM_CLOCK_END - 1);
	SMLM_CHECK(unit, idle(run_at(&h, SMLM_CLOCK_END - 1, GRANT),
	    SMLM_CLOCK_END));
	for (uint32_t i = 0; i < 2; i++) {
		r = run_at(&h, UINT64_MAX, GRANT);
		SMLM_CHECK(unit, r.reason == SMLM_RUN_ENDED && r.spent == 0 &&
		    r.wake == SMLM_NEVER);
	}
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == TRANCHE);
	host_close(&h);
}

/*
 * A process that ends takes its deadline with it: the host is not told to come
 * back for it.  One armed for a process that has ended is taken out by a
 * tranche of its app and wakes nothing.
 */
static void
test_ended_process(smlm_unit_t *unit)
{
	const uint32_t *stack;
	smlm_result_t r;
	smlm_call_t end;
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	const smlm_exchange_t p = write_exchange(&code, functions);
	host_t h;

	host_open(unit, &h, &p, (smlm_config_t){ 0 });
	arm(&h, 0, 0, 100);
	r = run_at(&h, 1, GRANT);
	SMLM_CHECK(unit, smlm_engine_ended(h.e, 0, 0, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_RETURNED);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, idle(run_at(&h, 100, GRANT), SMLM_NEVER));
	/* Nothing of this build ends a waiting process and leaves its entry. */
	arm(&h, 1, 0, 200);
	r = run_at(&h, 200, GRANT);
	SMLM_CHECK_EQ(unit, r.spent, TRANCHE);
	SMLM_CHECK(unit, r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 0 &&
	    smlm_engine_served(h.e, 1) == TRANCHE);
	host_close(&h);
}

/*
 * A process that ends takes a deadline with it that is due already, in its own
 * turn: the service allowance keeps the source, which was ready, from its turn,
 * and then it is ready no longer.
 */
static void
test_ended_when_due(smlm_unit_t *unit)
{
	smlm_result_t r;
	smlm_asm_t code = { .size = 0 };
	uint32_t functions[2];
	const smlm_exchange_t p = write_exchange(&code, functions);
	host_t h;

	host_open(unit, &h, &p, (smlm_config_t){ .period = PERIOD,
	    .service_cap = SMLM_ISA_MAXSTEP });
	arm(&h, 1, 0, 1);
	arm(&h, 0, 0, 2);
	r = run_at(&h, 1, TRANCHE);
	SMLM_CHECK(unit, r.spent == TRANCHE &&
	    smlm_engine_served(h.e, 1) == TRANCHE);
	r = run_at(&h, 2, 1);
	SMLM_CHECK_EQ(unit, smlm_engine_scheduler(h.e)->service->sources
	    .ready_count, 1);
	r = run_at(&h, 2, GRANT);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, smlm_engine_served(h.e, 0) == 0);
	host_close(&h);
}

#ifdef SMLM_TIMERS_COUNTED
/*
 * An engine with nothing armed reads the first due time once at an observation
 * and once for the wake time, and does nothing else; a tranche plays the
 * matches of one removal and searches for the slot of its process.
 */
static void
test_engine_work(smlm_unit_t *unit)
{
	host_t h;

	waiting_open(unit, &h, (smlm_config_t){ .queues = 2,
	    .queue_records = 2 });
	smlm_timers_work = (smlm_timers_work_t){ 0 };
	SMLM_CHECK(unit, idle(run_at(&h, 5, GRANT), SMLM_NEVER));
	SMLM_CHECK_EQ(unit, smlm_timers_work.reads, 2);
	SMLM_CHECK_EQ(unit, smlm_timers_work.matches, 0);
	SMLM_CHECK_EQ(unit, smlm_timers_work.probes, 0);
	arm(&h, 1, 0, 9);
	smlm_timers_work = (smlm_timers_work_t){ 0 };
	(void)run_at(&h, 9, GRANT);
	SMLM_CHECK(unit, smlm_timers_work.matches <= log2_up(3 * RECEIVERS) +
	    log2_up(2));
	SMLM_CHECK(unit, smlm_timers_work.probes <= log2_up(RECEIVERS + 1));
	host_close(&h);
}
#endif

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_every_order),
	SMLM_UNIT_CASE(test_random),
	SMLM_UNIT_CASE(test_tables),
#ifdef SMLM_TIMERS_COUNTED
	SMLM_UNIT_CASE(test_matches),
#endif
	SMLM_UNIT_CASE(test_wake_time),
	SMLM_UNIT_CASE(test_order_and_accounts),
	SMLM_UNIT_CASE(test_every_grant),
	SMLM_UNIT_CASE(test_service_cap),
	SMLM_UNIT_CASE(test_removed_when_due),
	SMLM_UNIT_CASE(test_end_of_time),
	SMLM_UNIT_CASE(test_ended_process),
	SMLM_UNIT_CASE(test_ended_when_due),
#ifdef SMLM_TIMERS_COUNTED
	SMLM_UNIT_CASE(test_engine_work),
#endif
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, COUNT(cases), argc, argv));
}
