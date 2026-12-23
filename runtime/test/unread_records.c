/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The counting test of an unread trace: an engine whose port has no trace
 * sink builds no record and is told no decision, and what it does is what it
 * does with one.
 *
 * The engine is compiled with its call of the scheduler's loop renamed to
 * counted_sched_run(), which counts the decisions reported and notes every
 * step, and it is linked with the writer's functions below, which count the
 * records asked of them in place of building any.  So the counts are of the
 * records the engine asks for and of the decisions the scheduler reports; a
 * decision that the scheduler gathers and tells nobody is not counted.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "scheduler.h"
#include "smlmicro.h"
#include "trace_writer.h"
#include "unit.h"
#include "vectors.h"

#define	ARENA_BYTES	65536
#define	STEPS_MAX	256

/* What one scenario did: two of them compare byte for byte. */
typedef struct done {
	size_t			steps;
	struct {
		uint32_t	kind;
		uint32_t	worker;
		uint32_t	fuel;
	}			step[STEPS_MAX];
	smlm_result_t		stopped;	/* the run a stop ended */
	smlm_result_t		last;
	uint32_t		ended;
} done_t;

/* The counts of the scenario under way; refuse_at is 0 for never. */
static struct {
	uint32_t	built;
	uint32_t	decisions;
	uint32_t	refuse_at;
	done_t		*done;
	void		(*decided)(void *ctx, const smlm_sched_decision_t *d);
	void		*ctx;
} counts;

/* A record asked for; the sink refuses the one numbered refuse_at. */
static void
count_record(smlm_trace_writer_t *w)
{
	counts.built++;
	if (counts.built == counts.refuse_at)
		w->ended = true;
}

void
smlm_trace_writer_init(smlm_trace_writer_t *w, smlm_trace_sink_fn *sink,
    void *ctx)
{
	*w = (smlm_trace_writer_t){ .sink = sink, .ctx = ctx };
}

void
smlm_trace_build_init(smlm_trace_writer_t *w, uint64_t, uint32_t, uint32_t,
    const smlm_config_t *, uint32_t, uint32_t)
{
	count_record(w);
}

void
smlm_trace_build_start(smlm_trace_writer_t *w, uint64_t)
{
	count_record(w);
}

void
smlm_trace_build_record(smlm_trace_writer_t *w, uint64_t, uint32_t,
    const smlm_event_t *)
{
	count_record(w);
}

void
smlm_trace_build_return(smlm_trace_writer_t *w, uint64_t,
    const smlm_result_t *)
{
	count_record(w);
}

#define	COUNT_FIELDS(name)						\
void									\
smlm_trace_build_##name(smlm_trace_writer_t *w, uint64_t,		\
    const smlm_trace_##name##_fields_t *)				\
{									\
	count_record(w);						\
}

COUNT_FIELDS(result)
COUNT_FIELDS(run)
COUNT_FIELDS(observe)
COUNT_FIELDS(admit)
COUNT_FIELDS(stop)
COUNT_FIELDS(period)
COUNT_FIELDS(round)
COUNT_FIELDS(verdict)
COUNT_FIELDS(dispatch)
COUNT_FIELDS(pass)
COUNT_FIELDS(turn_end)
COUNT_FIELDS(tranche)

static void
count_decision(void *ctx, const smlm_sched_decision_t *d)
{
	counts.decisions++;
	counts.decided(ctx, d);
}

static void
note_step(void *ctx SMLM_UNUSED, const smlm_sched_t *s SMLM_UNUSED,
    smlm_sched_step_t step)
{
	done_t *done = counts.done;

	if (done->steps < STEPS_MAX) {
		done->step[done->steps].kind = step.kind;
		done->step[done->steps].worker = step.worker.app;
		done->step[done->steps].fuel = step.fuel;
	}
	done->steps++;
}

/* The engine's call of smlm_sched_run(). */
smlm_sched_result_t	counted_sched_run(smlm_sched_t *s,
			    const smlm_sched_env_t *env, smlm_fuel_t grant);

smlm_sched_result_t
counted_sched_run(smlm_sched_t *s, const smlm_sched_env_t *env,
    smlm_fuel_t grant)
{
	smlm_sched_env_t counted = *env;

	counts.decided = env->decided;
	if (env->decided != NULL)
		counted.decided = count_decision;
	counted.step = note_step;
	return (smlm_sched_run(s, &counted, grant));
}

/* Each reading enters a period; the fifth and later repeat one value. */
static uint64_t
now(void *ctx)
{
	uint32_t *reads = ctx;

	if (*reads < 5)
		++*reads;
	return (*reads * (uint64_t)25);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

static bool
take(void *ctx SMLM_UNUSED, const void *bytes SMLM_UNUSED,
    size_t count SMLM_UNUSED)
{
	return (true);
}

/*
 * Two apps of the yield program over one queue and a period of 10 ticks,
 * with two records posted: a run that a stop ends, then one to the end of
 * both.  The counts start at zero and stand for the whole scenario.
 */
static void
scenario(smlm_unit_t *unit, bool sink, uint32_t refuse_at, done_t *done)
{
	const smlm_process_vector_t *p =
	    smlm_process_vector_named("isa/yield/yield");
	/* RET 1, which gives the app's process the word it owes. */
	const smlm_vector_edit_t edit = { .at = 3, .was = 0x0700,
	    .now = 0x2201 };
	const smlm_class_t class = { .entry = p->entry,
	    .stack_bytes = p->stack_words * (uint32_t)sizeof(uint32_t),
	    .heap_space_bytes = 64, SMLM_STARTS(1) };
	const smlm_event_t event = { .kind = 1, .value = 2 };
	const smlm_config_t cfg = { .apps = 2, .queues = 1,
	    .queue_records = 4, .period = 10,
	    .fast_bytes = ARENA_BYTES / 2, .normal_bytes = ARENA_BYTES / 2 };
	size_t normal = smlm_required(&cfg, SMLM_MEMORY_NORMAL);
	size_t fast = smlm_required(&cfg, SMLM_MEMORY_FAST);
	uint8_t code[SMLM_SAMPLE_MAX];
	const smlm_vector_t v = smlm_vector_edited(p->program, code,
	    sizeof(code), &edit, 1);
	uint8_t *bytes = smlm_unit_alloc(SMLM_SAMPLE_MAX);
	smlm_arena_t arenas[] = {
		{ smlm_unit_alloc(normal), normal, SMLM_MEMORY_NORMAL },
		{ smlm_unit_alloc(fast), fast, SMLM_MEMORY_FAST },
	};
	uint32_t reads = 0;
	const smlm_port_t port = { .ctx = &reads, .now = now, .alarm = alarm,
	    .trace = sink ? take : NULL, .tick_hz = 1000000 };
	const smlm_image_t image = { .bytes = bytes,
	    .size = smlm_sample_app(v.code, v.code_bytes, v.table,
	    v.table_bytes, &class, 1, bytes) };
	const uint32_t *stack;
	smlm_engine_t *e;
	smlm_call_t end;

	memset(done, 0, sizeof(*done));
	memset(&counts, 0, sizeof(counts));
	counts.refuse_at = refuse_at;
	counts.done = done;
	SMLM_CHECK_EQ(unit, smlm_init(&e, arenas, 2, &cfg, &port), SMLM_OK);
	for (uint32_t i = 0; i < cfg.apps; i++)
		SMLM_CHECK_EQ(unit, smlm_load(e, &image, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(e), SMLM_OK);
	SMLM_CHECK(unit, smlm_post_isr(e, 0, &event));
	SMLM_CHECK(unit, smlm_post_isr(e, 0, &event));
	smlm_request_stop(e);
	done->stopped = smlm_run(e, 1000, SMLM_NEVER);
	done->last = smlm_run(e, 1000, SMLM_NEVER);
	for (uint32_t i = 0; i < cfg.apps; i++)
		done->ended += smlm_engine_ended(e, i, 0, &end, &stack);
	SMLM_CHECK_EQ(unit, done->stopped.reason, SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, done->last.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, done->ended, cfg.apps);
	SMLM_CHECK(unit, done->steps <= STEPS_MAX);
	free(arenas[0].base);
	free(arenas[1].base);
	free(bytes);
}

/* With a sink the counts count; without one nothing is built or reported. */
static void
test_unread(smlm_unit_t *unit)
{
	done_t read, unread;

	scenario(unit, true, 0, &read);
	SMLM_CHECK(unit, counts.decisions > 0);
	SMLM_CHECK(unit, counts.built > counts.decisions);
	scenario(unit, false, 0, &unread);
	SMLM_CHECK_EQ(unit, counts.built, 0);
	SMLM_CHECK_EQ(unit, counts.decisions, 0);
	SMLM_CHECK(unit, memcmp(&read, &unread, sizeof(read)) == 0);
}

/*
 * A sink that refuses a record reads no later one: none is built after it,
 * and a run that begins after it is told no decision.  The fourth record is
 * the result of the start, before both runs; the twentieth lies inside the
 * second run, whose decisions are reported to its end and built no more.
 */
static void
test_refused(smlm_unit_t *unit)
{
	done_t read, refused;
	uint32_t decisions;

	scenario(unit, true, 0, &read);
	decisions = counts.decisions;
	SMLM_CHECK(unit, counts.built > 20);
	scenario(unit, true, 4, &refused);
	SMLM_CHECK_EQ(unit, counts.built, 4);
	SMLM_CHECK_EQ(unit, counts.decisions, 0);
	SMLM_CHECK(unit, memcmp(&read, &refused, sizeof(read)) == 0);
	scenario(unit, true, 20, &refused);
	SMLM_CHECK_EQ(unit, counts.built, 20);
	SMLM_CHECK_EQ(unit, counts.decisions, decisions);
	SMLM_CHECK(unit, memcmp(&read, &refused, sizeof(read)) == 0);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_unread),
	SMLM_UNIT_CASE(test_refused),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
