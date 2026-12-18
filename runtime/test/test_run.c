/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm_start and smlm_run over loaded apps (design section 14, "Running";
 * section 11, "Engine loop"): an app loaded with a test descriptor
 * (engine.h) runs nothing before smlm_start, then runs to its end on the
 * fuel of one or several grants, and a run returns for a stop request and
 * for its deadline on the port's clock, arming the alarm while it runs.
 *
 * The body is the process "yield" of spec/isa (LI r0,7; YIELD; HALT r0)
 * with its HALT, which an app may not hold, made RET r0,1, and placed in an
 * image by the container samples: its YIELD ends a turn, so a run observes
 * the clock in the middle of the program, and its RET returns the value
 * the program computes, which smlm_engine_ended() reports.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "interp.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "unit.h"
#include "vectors.h"

/* The clock readings a test port gives, the last one repeated. */
#define READINGS	4

/* The bytes of each arena: room for a few small apps. */
#define ARENA_BYTES	65536

/*
 * A port whose clock gives the readings in order and which, at the read
 * numbered stop_at (from 1), requests a stop as a handler on the engine's
 * core would.  It records the alarm's last setting and how often it was
 * set.
 */
typedef struct {
	smlm_engine_t	*e;
	uint64_t	 readings[READINGS];
	uint32_t	 reads;
	uint32_t	 stop_at;
	uint64_t	 alarm;
	uint32_t	 alarms;
} port_t;

typedef struct {
	port_t		 port;
	uint8_t		*normal;
	uint8_t		*fast;
	smlm_engine_t	*e;
} fixture_t;

typedef struct {
	uint8_t		*bytes;
	size_t		 size;
} image_t;

static uint64_t
now(void *ctx)
{
	port_t *p = ctx;
	uint64_t reading;

	reading = p->readings[p->reads < READINGS ? p->reads : READINGS - 1];
	p->reads++;
	if (p->reads == p->stop_at)
		smlm_request_stop(p->e);
	return (reading);
}

static void
alarm(void *ctx, uint64_t at)
{
	port_t *p = ctx;

	p->alarm = at;
	p->alarms++;
}

static void
fixture_init(smlm_unit_t *unit, fixture_t *f, uint32_t options)
{
	smlm_config_t cfg = { .apps = 2, .fast_bytes = ARENA_BYTES / 2,
	    .normal_bytes = ARENA_BYTES / 2, .options = options };
	smlm_port_t port;
	smlm_arena_t arenas[2];

	memset(f, 0, sizeof(*f));
	f->port.alarm = SMLM_NEVER;
	port = (smlm_port_t){ .ctx = &f->port, .now = now, .alarm = alarm,
	    .tick_hz = 1000000 };
	f->normal = smlm_unit_alloc(smlm_required(&cfg, SMLM_MEMORY_NORMAL));
	f->fast = smlm_unit_alloc(smlm_required(&cfg, SMLM_MEMORY_FAST));
	arenas[0] = (smlm_arena_t){ .base = f->normal,
	    .bytes = smlm_required(&cfg, SMLM_MEMORY_NORMAL),
	    .memory_class = SMLM_MEMORY_NORMAL };
	arenas[1] = (smlm_arena_t){ .base = f->fast,
	    .bytes = smlm_required(&cfg, SMLM_MEMORY_FAST),
	    .memory_class = SMLM_MEMORY_FAST };
	SMLM_CHECK_EQ(unit, smlm_init(&f->e, arenas, 2, &cfg, &port),
	    SMLM_OK);
	f->port.e = f->e;
}

static void
fixture_free(fixture_t *f)
{
	free(f->normal);
	free(f->fast);
}

/* The image of program v, in memory of its own. */
static image_t
image_of(const smlm_vector_t *v)
{
	image_t image;

	image.bytes = smlm_unit_alloc(SMLM_SAMPLE_MAX);
	image.size = smlm_sample_program(v->code, v->code_bytes, v->table,
	    v->table_bytes, image.bytes);
	return (image);
}

/* Loads image into the next slot with the body of process p. */
static smlm_err
load_body(fixture_t *f, const image_t *image, const smlm_process_vector_t *p,
    uint32_t entry)
{
	smlm_image_t host = { .bytes = image->bytes, .size = image->size };
	smlm_body_t body = { .entry = smlm_function_id(entry),
	    .stack_words = smlm_words(p->stack_words) };

	return (smlm_load_body(f->e, &host, &body));
}

static const smlm_process_vector_t *
yield_process(void)
{
	return (smlm_process_vector_named("isa/yield/yield"));
}

/* Whether the process of slot returned one word, value. */
static bool
returned(const fixture_t *f, uint32_t slot, uint32_t value)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(f->e, slot, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_RETURNED && end.words == 1 &&
	    stack[0] == value);
}

/* Whether the process of slot has ended. */
static bool
ended(const fixture_t *f, uint32_t slot)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(f->e, slot, &end, &stack));
}

/* The image of the yield program as an app's, returning value. */
static image_t
app_image(uint32_t value)
{
	const smlm_vector_edit_t edits[] = {
		{ .at = 1, .was = 7, .now = value },
		{ .at = 3, .was = 0x0700, .now = 0x2201 },
	};
	uint8_t code[SMLM_SAMPLE_MAX];
	smlm_vector_t v;

	v = smlm_vector_edited(yield_process()->program, code, sizeof(code),
	    edits, 2);
	return (image_of(&v));
}

/* The fuel the yield body spends from its start to its RET, in *cost. */
static void
yield_cost(smlm_unit_t *unit, uint32_t *cost)
{
	const smlm_process_vector_t *p = yield_process();
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load_body(&f, &image, p, p->entry), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	*cost = r.spent;
	fixture_free(&f);
	free(image.bytes);
}

/*
 * Nothing runs before smlm_start; after it the body runs to its RET on
 * one grant, and the next run finds nothing runnable.
 */
static void
test_runs_after_start(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p = yield_process();
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load_body(&f, &image, p, p->entry), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, 0);
	SMLM_CHECK(unit, r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, !ended(&f, 0));

	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	/* A started engine takes no further app, and starts once. */
	SMLM_CHECK_EQ(unit, load_body(&f, &image, p, p->entry),
	    SMLM_ERR_UNSUPPORTED);
	SMLM_CHECK(unit, smlm_engine_app(f.e, 1) == NULL);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK(unit, r.spent > 0 && r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, returned(&f, 0, 7));
	/* The run armed no alarm: its deadline is SMLM_NEVER. */
	SMLM_CHECK_EQ(unit, f.port.alarms, 0);

	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, 0);
	fixture_free(&f);
	free(image.bytes);
}

/*
 * A grant smaller than the body is cut and resumed: each run that returns
 * for want of fuel names the cost of the next unit, a grant of exactly
 * that commits it, and the runs together spend what one uncut run does.
 */
static void
test_grants_preempt(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p = yield_process();
	uint32_t grant, runs, total, uncut;
	smlm_result_t r;
	fixture_t f;
	image_t image;

	uncut = 0;
	yield_cost(unit, &uncut);
	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load_body(&f, &image, p, p->entry), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	grant = 1;
	total = 0;
	runs = 0;
	do {
		r = smlm_run(f.e, grant, SMLM_NEVER);
		SMLM_CHECK(unit, r.spent <= grant);
		total += r.spent;
		runs++;
		if (r.reason == SMLM_RUN_GRANT) {
			SMLM_CHECK(unit, r.needed >= 1 &&
			    r.needed <= SMLM_ISA_MAXSTEP);
			SMLM_CHECK(unit, r.wake == 0);
			/* Want of fuel leaves less than MAXSTEP unspent. */
			SMLM_CHECK(unit, grant - r.spent < SMLM_ISA_MAXSTEP);
			SMLM_CHECK(unit, !ended(&f, 0));
			grant = r.needed;
		}
	} while (r.reason == SMLM_RUN_GRANT && runs < 16);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK(unit, runs >= 2);
	SMLM_CHECK_EQ(unit, total, uncut);
	SMLM_CHECK(unit, returned(&f, 0, 7));
	fixture_free(&f);
	free(image.bytes);
}

/*
 * A stop requested before a run returns at its first poll with nothing
 * spent, and is consumed; one requested by a handler during a run, here at
 * the clock reading of the turn the YIELD ends, returns at the next poll,
 * and the next run finishes the body.
 */
static void
test_stop(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p = yield_process();
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load_body(&f, &image, p, p->entry), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	smlm_request_stop(f.e);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, r.spent, 0);
	SMLM_CHECK(unit, r.wake == 0);

	/* The next run reads the clock at its entry and at the turn's end. */
	f.port.stop_at = f.port.reads + 2;
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_STOP);
	SMLM_CHECK(unit, r.spent > 0 && r.wake == 0);
	SMLM_CHECK(unit, !ended(&f, 0));

	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK(unit, returned(&f, 0, 7));
	fixture_free(&f);
	free(image.bytes);
}

/*
 * A deadline the entry's reading has reached returns with nothing spent
 * and no alarm set.  One that the clock reaches at the turn's end returns
 * there, after the run armed the alarm for it at its first hand-out and
 * disarmed it at its return.
 */
static void
test_deadline(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p = yield_process();
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	f.port.readings[0] = 60;
	f.port.readings[1] = 60;
	f.port.readings[2] = 100;
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load_body(&f, &image, p, p->entry), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	r = smlm_run(f.e, 1000, 60);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_DEADLINE);
	SMLM_CHECK_EQ(unit, r.spent, 0);
	SMLM_CHECK_EQ(unit, f.port.alarms, 0);

	r = smlm_run(f.e, 1000, 80);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_DEADLINE);
	SMLM_CHECK(unit, r.spent > 0 && r.wake == 0);
	SMLM_CHECK_EQ(unit, f.port.alarms, 2);
	SMLM_CHECK(unit, f.port.alarm == SMLM_NEVER);
	SMLM_CHECK(unit, !ended(&f, 0));

	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK(unit, returned(&f, 0, 7));
	fixture_free(&f);
	free(image.bytes);
}

/*
 * Two apps each run their body to its end, in single-step mode too; an
 * app loaded without a body has no process and is never run.
 */
static void
test_two_apps(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p = yield_process();
	image_t first, second;
	smlm_image_t host;
	smlm_result_t r;
	fixture_t f;

	first = app_image(7);
	second = app_image(9);
	for (uint32_t options = 0; options <= SMLM_OPTION_SINGLE_STEP;
	    options += SMLM_OPTION_SINGLE_STEP) {
		fixture_init(unit, &f, options);
		SMLM_CHECK_EQ(unit, load_body(&f, &first, p, p->entry),
		    SMLM_OK);
		SMLM_CHECK_EQ(unit, load_body(&f, &second, p, p->entry),
		    SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
		r = smlm_run(f.e, 1000, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
		SMLM_CHECK(unit, returned(&f, 0, 7));
		SMLM_CHECK(unit, returned(&f, 1, 9));
		fixture_free(&f);
	}

	fixture_init(unit, &f, 0);
	host = (smlm_image_t){ .bytes = first.bytes, .size = first.size };
	SMLM_CHECK_EQ(unit, smlm_load(f.e, &host, NULL, NULL), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, 0);
	fixture_free(&f);
	free(first.bytes);
	free(second.bytes);
}

/*
 * A body that breaks a class rule fails the load, which leaves its slot
 * empty: an entry function the code does not have, and a stack that does
 * not hold the entry frame.
 */
static void
test_body_refused(smlm_unit_t *unit)
{
	const smlm_process_vector_t *p = yield_process();
	smlm_image_t host;
	smlm_body_t body;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load_body(&f, &image, p, p->entry + 1),
	    SMLM_ERR_IMAGE);
	SMLM_CHECK(unit, smlm_engine_app(f.e, 0) == NULL);
	host = (smlm_image_t){ .bytes = image.bytes, .size = image.size };
	body = (smlm_body_t){ .entry = smlm_function_id(p->entry),
	    .stack_words = smlm_words(0) };
	SMLM_CHECK_EQ(unit, smlm_load_body(f.e, &host, &body),
	    SMLM_ERR_IMAGE);
	SMLM_CHECK(unit, smlm_engine_app(f.e, 0) == NULL);
	fixture_free(&f);
	free(image.bytes);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_runs_after_start),
	SMLM_UNIT_CASE(test_grants_preempt),
	SMLM_UNIT_CASE(test_stop),
	SMLM_UNIT_CASE(test_deadline),
	SMLM_UNIT_CASE(test_two_apps),
	SMLM_UNIT_CASE(test_body_refused),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
