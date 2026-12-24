/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A turn as one call of the interpreter, under the engine: where the polls of
 * a run fall, a stop at every fuel count of it, and the alarm of a deadline
 * that falls inside a call.
 *
 * Two apps run a loop of steps of several prices, for more than a turn each,
 * so that turns end for want of credit and at an end, and rounds start.  The
 * run in single steps polls before every unit, so its polls are the
 * boundaries of the units, and where the polls of a run must fall is computed
 * from those boundaries and the ends of the turns by the rule alone.
 *
 * SMLM_COUNTED_LOADS builds the file over an engine that counts its loads of
 * the stop flag (stop_loads.h), and with the test of that count.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "cleanup_fuel.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "interp.h"
#include "peers.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_trace.h"
#include "smlmicro.h"
#ifdef SMLM_COUNTED_LOADS
#include "stop_loads.h"
#endif
#include "trace_reader.h"
#include "unit.h"

#define ARENA_BYTES	65536
#define SINK_BYTES	16384
#define APPS		2

/*
 * The rounds of each app's loop, whose sums are what the apps return: the
 * first app's work takes two turns and a quarter, the second's most of one, so
 * the first runs alone from its second turn on.  A
 * round of loop_image()'s code costs ROUND_FUEL.
 */
#define ROUND_FUEL	5
static const uint32_t rounds[APPS] = {
	SMLM_ISA_TURN_SIZE * 9 / 4 / ROUND_FUEL,
	SMLM_ISA_TURN_SIZE * 7 / 8 / ROUND_FUEL,
};

/* More fuel than both apps spend, and room for a poll at each unit of it. */
#define GRANT		1000000
#define READINGS_MAX	64
#define POLLS_MAX	(4 * SMLM_ISA_TURN_SIZE)
#define DECISIONS_MAX	64

/* No stop, for the fuel from which a poll finds one. */
#define NO_STOP		UINT32_MAX

#ifdef SMLM_COUNTED_LOADS
uint32_t smlm_stop_loads;
uint32_t smlm_stop_set_from = UINT32_MAX;
#endif

/* The options an engine runs under: none, and single steps. */
static const uint32_t options[] = { 0, SMLM_OPTION_SINGLE_STEP };
#define OPTIONS_COUNT	(sizeof(options) / sizeof(options[0]))

/*
 * The host.  Its poll() keeps the fuel it is told of each poll of the run
 * under way; it requests a stop at the first poll from stop_from on; and it
 * rings an armed alarm at the first poll whose fuel is at its time, a clock
 * that runs with the fuel, while now() stands still between the runs.
 */
typedef struct {
	smlm_engine_t	*e;
	uint32_t	 stop_from;
	uint64_t	 alarm;
	uint32_t	 polls;
	uint32_t	 poll_at[POLLS_MAX];
	uint8_t		 trace[SINK_BYTES];
	size_t		 trace_bytes;
	/* The first app's saved PC at each clock reading, while it lives. */
	uint32_t	 pc_at[READINGS_MAX];
	uint32_t	 readings;
} host_t;

/* A decision of the scheduler as the trace holds it. */
typedef struct {
	smlm_trace_kind_t	kind;
	uint64_t		fuel;
	uint16_t		length;
	uint8_t			payload[16];
} decision_t;

typedef struct {
	host_t		 host;
	uint8_t		*normal;
	/* The apps' images, which the engine runs in place. */
	uint8_t		 images[APPS][SMLM_SAMPLE_MAX];
	uint32_t	 spent;		/* over the runs */
	uint32_t	 decision_count;
	decision_t	 decisions[DECISIONS_MAX];
} play_t;

static uint64_t
now(void *ctx)
{
	host_t *h = ctx;
	const smlm_process_t *process;

	if (h->e == NULL || smlm_engine_peers(h->e, 0) == NULL)
		return (0);
	process = smlm_engine_peers(h->e, 0)->slots[0].process;
	if (process != NULL && h->readings < READINGS_MAX)
		h->pc_at[h->readings++] = smlm_process_pc(process).raw;
	return (0);
}

static void
alarm(void *ctx, uint64_t at)
{
	((host_t *)ctx)->alarm = at;
}

static bool
take(void *ctx, const void *bytes, size_t count)
{
	host_t *h = ctx;

	if (count > SINK_BYTES - h->trace_bytes)
		abort();
	memcpy(h->trace + h->trace_bytes, bytes, count);
	h->trace_bytes += count;
	return (true);
}

static void
poll(void *ctx, uint32_t spent)
{
	host_t *h = ctx;

	if (h->polls == POLLS_MAX)
		abort();
	h->poll_at[h->polls++] = spent;
	if (spent >= h->stop_from || spent >= h->alarm)
		smlm_request_stop(h->e);
}

/*
 * The image of an app that adds count down to 1, dividing the sum by 1 in
 * each round for a step of a higher price:
 *         LI r0,count; LI r1,0; LI r2,1
 *   loop: ADD r1,r0; DIVU r1,r2; SUB r0,r2; JNZ r0,loop
 *         RET r1,1
 */
static size_t
loop_image(uint32_t count, uint8_t out[SMLM_SAMPLE_MAX])
{
	smlm_asm_t p = { .size = 0 };
	smlm_label_t loop;
	static const uint8_t table[] = { 0, 0, 0, 2 };
	const smlm_class_t class = { .entry = 0, .stack_bytes = 64,
	    .heap_space_bytes = 64, SMLM_STARTS(1) };

	smlm_op_li(&p, 0, count);
	smlm_op_li(&p, 1, 0);
	smlm_op_li(&p, 2, 1);
	loop = smlm_asm_here(&p);
	smlm_op_add(&p, 1, 0);
	smlm_op_divu(&p, 1, 2);
	smlm_op_sub(&p, 0, 2);
	smlm_op_jnz(&p, 0, loop);
	smlm_op_ret(&p, 1, 1);
	return (smlm_sample_app(p.bytes, smlm_asm_finish(&p), table,
	    sizeof(table), &class, 1, out));
}

/*
 * An engine with both apps loaded and started, under engine_options, whose port
 * has poll(), or none.
 */
static void
begin_with(smlm_unit_t *unit, play_t *p, uint32_t engine_options,
    void (*port_poll)(void *ctx, uint32_t spent))
{
	const smlm_config_t cfg = { .apps = APPS, .options = engine_options,
	    .normal_bytes = ARENA_BYTES };
	const smlm_port_t port = { .ctx = &p->host, .now = now, .alarm = alarm,
	    .trace = take, .poll = port_poll, .tick_hz = 1000000 };
	smlm_arena_t arena;

	memset(p, 0, sizeof(*p));
	p->host.stop_from = NO_STOP;
	p->host.alarm = SMLM_NEVER;
	p->normal = smlm_unit_alloc(smlm_required(&cfg, SMLM_MEMORY_NORMAL));
	arena = (smlm_arena_t){ .base = p->normal,
	    .bytes = smlm_required(&cfg, SMLM_MEMORY_NORMAL),
	    .memory_class = SMLM_MEMORY_NORMAL };
	SMLM_CHECK_EQ(unit, smlm_init(&p->host.e, &arena, 1, &cfg, &port),
	    SMLM_OK);
	for (uint32_t i = 0; i < APPS; i++) {
		const smlm_image_t image = { .bytes = p->images[i],
		    .size = loop_image(rounds[i], p->images[i]) };

		SMLM_CHECK_EQ(unit, smlm_load(p->host.e, &image, NULL, NULL),
		    SMLM_OK);
	}
	SMLM_CHECK_EQ(unit, smlm_start(p->host.e), SMLM_OK);
}

static void
begin(smlm_unit_t *unit, play_t *p, uint32_t engine_options)
{
	begin_with(unit, p, engine_options, poll);
}

static uint64_t
required(void *ctx SMLM_UNUSED, const uint8_t *init SMLM_UNUSED)
{
	return (0);
}

/* Starts reading the trace that p's engine wrote. */
static void
open_trace(smlm_trace_reader_t *r, const play_t *p)
{
	static const smlm_trace_limits_t limits = { .bytes = UINT64_MAX,
	    .records = UINT64_MAX, .memory = UINT64_MAX, .fuel = UINT64_MAX,
	    .loads = UINT64_MAX };
	static const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t), .required = required };

	smlm_trace_reader_init(r, SMLM_TRACE_MODE_TRACE, p->host.trace,
	    p->host.trace_bytes, &limits, &engine);
}

/* The decisions of p's trace, which reads as complete, in order. */
static void
read_decisions(smlm_unit_t *unit, play_t *p)
{
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	decision_t *d;

	open_trace(&r, p);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD) {
		if (rec.kind != SMLM_TRACE_KIND_ROUND &&
		    rec.kind != SMLM_TRACE_KIND_DISPATCH &&
		    rec.kind != SMLM_TRACE_KIND_PASS &&
		    rec.kind != SMLM_TRACE_KIND_TURN_END &&
		    rec.kind != SMLM_TRACE_KIND_VERDICT)
			continue;
		if (p->decision_count == DECISIONS_MAX ||
		    rec.length > sizeof(d->payload))
			abort();
		d = &p->decisions[p->decision_count++];
		*d = (decision_t){ .kind = rec.kind, .fuel = rec.fuel,
		    .length = rec.length };
		memcpy(d->payload, rec.payload, rec.length);
	}
	SMLM_CHECK_EQ(unit, r.status, SMLM_TRACE_STATUS_COMPLETE);
}

/* A run on grant, whose polls are the host's until the next. */
static smlm_result_t
run(play_t *p, uint32_t grant, uint64_t deadline)
{
	smlm_result_t r;

	p->host.polls = 0;
	r = smlm_run(p->host.e, grant, deadline);
	p->spent += r.spent;
	return (r);
}

/* Runs on what the apps still need, checks their results and frees. */
static void
finish(smlm_unit_t *unit, play_t *p)
{
	const uint32_t *stack;
	smlm_call_t end;

	p->host.stop_from = NO_STOP;
	SMLM_CHECK_EQ(unit, run(p, GRANT, SMLM_NEVER).reason, SMLM_RUN_IDLE);
	for (uint32_t i = 0; i < APPS; i++)
		SMLM_CHECK(unit, smlm_engine_ended(p->host.e, i, 0, &end, &stack) &&
		    end.result == SMLM_ISA_RESULT_RETURNED &&
		    stack[0] == rounds[i] * (rounds[i] + 1) / 2);
	read_decisions(unit, p);
	free(p->normal);
}

/* Both apps run to their ends in one run, with no stop. */
static play_t *
uncut(smlm_unit_t *unit, uint32_t engine_options)
{
	play_t *p = smlm_unit_alloc(sizeof(*p));

	begin(unit, p, engine_options);
	finish(unit, p);
	return (p);
}

/* The same units and the same decisions, at the same fuel. */
static bool
same_sequence(const play_t *a, const play_t *b)
{
	return (a->spent == b->spent &&
	    a->decision_count == b->decision_count &&
	    memcmp(a->decisions, b->decisions, sizeof(a->decisions)) == 0);
}

/*
 * The end of the call that holds the unit after fuel where no window ends it:
 * that of its turn, or, where the turn ends for want of a worker, the end of the
 * app's one process, whose cleanup is the turn's last unit and a call of its own.
 */
static uint32_t
call_end(const play_t *p, uint32_t fuel)
{
	for (uint32_t i = 0; i < p->decision_count; i++) {
		const decision_t *d = &p->decisions[i];
		const uint32_t at = (uint32_t)d->fuel;

		if (d->kind != SMLM_TRACE_KIND_TURN_END || at <= fuel)
			continue;
		return (d->payload[SMLM_TRACE_TURN_END_CAUSE_OFFSET] ==
		    SMLM_TRACE_TURN_END_CAUSE_NO_WORKER &&
		    at - CLEANUP_ALONE > fuel ? at - CLEANUP_ALONE : at);
	}
	return (UINT32_MAX);
}

/* The end of the turn that holds the unit after fuel, UINT32_MAX for none. */
static uint32_t
turn_end(const play_t *p, uint32_t fuel)
{
	for (uint32_t i = 0; i < p->decision_count; i++)
		if (p->decisions[i].kind == SMLM_TRACE_KIND_TURN_END &&
		    p->decisions[i].fuel > fuel)
			return ((uint32_t)p->decisions[i].fuel);
	return (UINT32_MAX);
}

/*
 * The poll after the one at fuel, by the rule: the units go on while they fit
 * a window begun at fuel, and the poll falls where one does not, or at the end
 * of the call.  steps is the run in single steps, whose polls are the
 * boundaries of the units.
 */
static uint32_t
next_poll(const play_t *steps, uint32_t fuel)
{
	uint32_t limit = fuel + SMLM_ISA_POLL, at = fuel;
	uint32_t end = call_end(steps, fuel);

	if (end < limit)
		limit = end;
	for (uint32_t i = 0; i < steps->host.polls; i++)
		if (steps->host.poll_at[i] <= limit &&
		    steps->host.poll_at[i] > at)
			at = steps->host.poll_at[i];
	return (at);
}

/*
 * The polls of a run over several turns are those of the rule: at most POLL
 * of fuel apart, no two at one fuel, and several inside a turn.  The run and
 * the one in single steps make one sequence of units and decisions.
 */
static void
test_polls_of_a_turn(smlm_unit_t *unit)
{
	play_t *steps = uncut(unit, SMLM_OPTION_SINGLE_STEP);
	play_t *p = uncut(unit, 0);
	uint32_t at = 0;

	SMLM_CHECK(unit, same_sequence(p, steps));
	/* Turns longer than two windows, and more than one of them. */
	SMLM_CHECK(unit, turn_end(p, 0) > 2 * SMLM_ISA_POLL);
	SMLM_CHECK(unit, p->spent > 2 * SMLM_ISA_TURN_SIZE);
	for (uint32_t i = 0; i < p->host.polls; i++) {
		SMLM_CHECK_EQ(unit, p->host.poll_at[i], at);
		at = next_poll(steps, at);
	}
	/* The last poll is the one behind which nothing is runnable. */
	SMLM_CHECK_EQ(unit, at, p->spent);
	free(p);
	free(steps);
}

/*
 * A stop requested once each fuel count of the run is spent: the run returns
 * STOP at the first poll from there on, having spent what that poll was told
 * and made no poll after it, and a later run completes the turn, with the
 * results, the units and the decisions of the run without a stop.
 */
static void
test_stop_at_every_count(smlm_unit_t *unit)
{
	play_t *whole, *cut = smlm_unit_alloc(sizeof(*cut));
	smlm_result_t r;
	uint32_t i;

	for (size_t o = 0; o < OPTIONS_COUNT; o++) {
		whole = uncut(unit, options[o]);
		i = 0;
		for (uint32_t stop = 0; stop <= whole->spent; stop++) {
			while (whole->host.poll_at[i] < stop)
				i++;
			begin(unit, cut, options[o]);
			cut->host.stop_from = stop;
			r = run(cut, GRANT, SMLM_NEVER);
			SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_STOP);
			SMLM_CHECK_EQ(unit, r.spent, whole->host.poll_at[i]);
			SMLM_CHECK_EQ(unit, cut->host.polls, i + 1);
			finish(unit, cut);
			SMLM_CHECK(unit, same_sequence(cut, whole));
		}
		free(whole);
	}
	free(cut);
}

/*
 * The run divided into grants of every size up to more than a turn, so that
 * the calls and their windows end anywhere: the same sequence, and no poll
 * more than POLL of fuel after the last.
 */
static void
test_every_grant(smlm_unit_t *unit)
{
	play_t *whole = uncut(unit, 0), *cut = smlm_unit_alloc(sizeof(*cut));
	smlm_result_t r;
	uint32_t last;

	for (uint32_t grant = SMLM_ISA_MAXSTEP;
	    grant <= SMLM_ISA_TURN_SIZE + SMLM_ISA_POLL; grant++) {
		begin(unit, cut, 0);
		while ((r = run(cut, grant, SMLM_NEVER)).reason ==
		    SMLM_RUN_GRANT) {
			last = 0;
			for (uint32_t i = 0; i < cut->host.polls; i++) {
				SMLM_CHECK(unit, cut->host.poll_at[i] - last <=
				    SMLM_ISA_POLL);
				last = cut->host.poll_at[i];
			}
			SMLM_CHECK(unit, r.spent - last <= SMLM_ISA_POLL);
		}
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
		finish(unit, cut);
		SMLM_CHECK(unit, same_sequence(cut, whole));
	}
	free(cut);
	free(whole);
}

/*
 * A deadline that falls inside the first call, which reads no clock: the alarm
 * was armed before the call, so its stop is found by the first poll once the
 * deadline has passed, and the turn goes on in a later run.
 */
static void
test_alarm_in_a_call(smlm_unit_t *unit)
{
	play_t *whole = uncut(unit, 0), *cut = smlm_unit_alloc(sizeof(*cut));
	uint32_t in_call = turn_end(whole, 0), i = 0;
	smlm_result_t r;

	for (uint32_t deadline = 1; deadline < in_call; deadline++) {
		while (whole->host.poll_at[i] < deadline)
			i++;
		begin(unit, cut, 0);
		r = run(cut, GRANT, deadline);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_STOP);
		SMLM_CHECK_EQ(unit, r.spent, whole->host.poll_at[i]);
		SMLM_CHECK(unit, cut->host.alarm == SMLM_NEVER);
		finish(unit, cut);
		SMLM_CHECK(unit, same_sequence(cut, whole));
	}
	free(cut);
	free(whole);
}

#ifdef SMLM_COUNTED_LOADS
/*
 * The flag itself is loaded once for each poll that the rule gives, in a run
 * to the end, and in one stopped at every fuel count of it: a call that its
 * own poll stopped makes no load behind that poll's.
 */
static void
test_one_load_a_poll(smlm_unit_t *unit)
{
	play_t *steps = uncut(unit, SMLM_OPTION_SINGLE_STEP);
	play_t *p = smlm_unit_alloc(sizeof(*p));
	smlm_result_t r;
	uint32_t at = 0, polls = 1;	/* the rule's last poll, and how many */

	for (uint32_t stop = 0; stop <= steps->spent; stop++) {
		if (at < stop) {
			at = next_poll(steps, at);
			polls++;
		}
		/* The rule's polls go on to the end of the run. */
		SMLM_CHECK(unit, at >= stop);
		begin(unit, p, 0);
		p->host.stop_from = stop;
		smlm_stop_loads = 0;
		r = run(p, GRANT, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_STOP);
		SMLM_CHECK_EQ(unit, r.spent, at);
		SMLM_CHECK_EQ(unit, smlm_stop_loads, polls);
		finish(unit, p);
	}
	free(p);
	smlm_stop_loads = 0;
	free(uncut(unit, 0));
	SMLM_CHECK_EQ(unit, smlm_stop_loads, polls);
	free(steps);
}
#endif

#ifdef SMLM_COUNTED_LOADS
/*
 * With no poll() of the port, a run is stopped by each of its polls in turn,
 * set_from being the load that first reads the flag as set: at the fuel where
 * the rule puts that poll, with no load behind it, and with results that the
 * stop does not change.  A run that no poll stops makes the rule's polls.
 */
static void
test_stop_with_no_port_poll(smlm_unit_t *unit)
{
	play_t *steps = uncut(unit, SMLM_OPTION_SINGLE_STEP);
	play_t *p = smlm_unit_alloc(sizeof(*p));
	smlm_result_t r;
	uint32_t at = 0, polls;	/* the rule's poll under way, and its number */

	for (polls = 1;; polls++) {
		begin_with(unit, p, 0, NULL);
		smlm_stop_loads = 0;
		smlm_stop_set_from = polls;
		r = run(p, GRANT, SMLM_NEVER);
		smlm_stop_set_from = UINT32_MAX;
		if (r.reason != SMLM_RUN_STOP)
			break;
		SMLM_CHECK_EQ(unit, r.spent, at);
		SMLM_CHECK_EQ(unit, smlm_stop_loads, polls);
		finish(unit, p);
		at = next_poll(steps, at);
	}
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, steps->spent);
	SMLM_CHECK_EQ(unit, smlm_stop_loads, polls - 1);
	SMLM_CHECK_EQ(unit, at, steps->spent);
	finish(unit, p);
	free(p);
	free(steps);
}
#endif

/*
 * A process that goes on into its next turn inside its call against one whose
 * every turn is a call: one app runs alone once the other has ended, and the
 * whole trace, every clock reading, poll and decision with its fuel, is the same
 * bytes, in a run to the end and in one stopped at each of its polls.
 */
static void
test_turns_in_place(smlm_unit_t *unit)
{
	play_t *whole = uncut(unit, 0);
	play_t *ways[2];
	uint32_t last;

	for (size_t w = 0; w < 2; w++)
		ways[w] = smlm_unit_alloc(sizeof(*ways[w]));
	for (uint32_t i = 0; i <= whole->host.polls; i++) {
		for (size_t w = 0; w < 2; w++) {
			begin(unit, ways[w], 0);
			smlm_engine_set_turns_in_place(ways[w]->host.e, w == 1);
			if (i < whole->host.polls)
				ways[w]->host.stop_from = whole->host.poll_at[i];
			(void)run(ways[w], GRANT, SMLM_NEVER);
			finish(unit, ways[w]);
		}
		SMLM_CHECK(unit, ways[0]->host.trace_bytes ==
		    ways[1]->host.trace_bytes);
		SMLM_CHECK(unit, memcmp(ways[0]->host.trace,
		    ways[1]->host.trace, ways[0]->host.trace_bytes) == 0);
		if (i < whole->host.polls)
			continue;
		/*
		 * The last end of a turn of the first app: a turn that goes on in
		 * its call leaves the saved PC where the call began.
		 */
		last = ways[1]->host.readings - 1;
		SMLM_CHECK_EQ(unit, ways[0]->host.readings, last + 1);
		SMLM_CHECK_EQ(unit, ways[1]->host.pc_at[last],
		    ways[1]->host.pc_at[last - 1]);
		SMLM_CHECK(unit, ways[0]->host.pc_at[last] !=
		    ways[0]->host.pc_at[last - 1]);
	}
	free(ways[0]);
	free(ways[1]);
	free(whole);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_turns_in_place),
#ifdef SMLM_COUNTED_LOADS
	SMLM_UNIT_CASE(test_stop_with_no_port_poll),
	SMLM_UNIT_CASE(test_one_load_a_poll),
#endif
	SMLM_UNIT_CASE(test_polls_of_a_turn),
	SMLM_UNIT_CASE(test_stop_at_every_count),
	SMLM_UNIT_CASE(test_every_grant),
	SMLM_UNIT_CASE(test_alarm_in_a_call),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
