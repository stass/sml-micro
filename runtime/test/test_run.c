/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm_start and smlm_run over loaded apps: an app loaded with a test
 * descriptor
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

#include "cleanup_fuel.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "interp.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_trace.h"
#include "smlmicro.h"
#include "trace_reader.h"
#include "unit.h"
#include "vectors.h"

/* The clock readings a test port gives, the last one repeated. */
#define READINGS	4

/* The bytes of each arena: room for a few small apps. */
#define ARENA_BYTES	65536

/* The bytes a test's trace sink holds. */
#define SINK_BYTES	4096

/*
 * A trace sink over cap bytes of a buffer, at least the reserve, as
 * smlmicro.h states one: it refuses a record that would leave less than
 * SMLM_TRACE_SINK_RESERVE, takes the one record that follows into the
 * reserve, and refuses every record after that.
 */
typedef struct {
	uint8_t		 bytes[SINK_BYTES];
	size_t		 used;
	size_t		 cap;
	uint32_t	 refusals;
} sink_t;

/*
 * A port whose clock gives the readings in order and which, at the read
 * numbered stop_at (from 1), requests a stop as a handler on the engine's
 * core would, and at the read numbered post_at posts posted to queue 0.
 * Its poll() requests a stop at the first poll whose spent figure is at
 * least poll_stop, when that is not 0, as a replay does.  It records the
 * alarm's last setting and how often it was set, and writes the trace to
 * sink, if it has one.
 */
typedef struct {
	smlm_engine_t	*e;
	uint64_t	 readings[READINGS];
	uint32_t	 reads;
	uint32_t	 stop_at;
	uint32_t	 post_at;
	smlm_event_t	 posted;
	uint32_t	 poll_stop;
	uint32_t	 polls;
	uint64_t	 alarm;
	uint32_t	 alarms;
	sink_t		*sink;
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
	if (p->reads == p->post_at)
		(void)smlm_post_isr(p->e, 0, &p->posted);
	return (reading);
}

static void
port_poll(void *ctx, uint32_t spent)
{
	port_t *p = ctx;

	p->polls++;
	if (p->poll_stop != 0 && spent >= p->poll_stop) {
		smlm_request_stop(p->e);
		p->poll_stop = 0;
	}
}

static bool
take(void *ctx, const void *bytes, size_t count)
{
	sink_t *s = ((port_t *)ctx)->sink;
	size_t room = s->cap - s->used;

	if (s->refusals == 0 && count > room - SMLM_TRACE_SINK_RESERVE) {
		s->refusals++;
		return (false);
	}
	if (s->refusals > 1 || count > room)
		return (false);
	if (s->refusals == 1)
		s->refusals++;
	memcpy(s->bytes + s->used, bytes, count);
	s->used += count;
	return (true);
}

static void
alarm(void *ctx, uint64_t at)
{
	port_t *p = ctx;

	p->alarm = at;
	p->alarms++;
}

/*
 * An engine of two apps over cfg's period, queues and options, whose port
 * writes the trace to sink, if not NULL.
 */
static void
fixture_with(smlm_unit_t *unit, fixture_t *f, smlm_config_t cfg,
    sink_t *sink)
{
	smlm_port_t port;
	smlm_arena_t arenas[2];

	cfg.apps = 2;
	cfg.fast_bytes = ARENA_BYTES / 2;
	cfg.normal_bytes = ARENA_BYTES / 2;
	memset(f, 0, sizeof(*f));
	f->port.alarm = SMLM_NEVER;
	f->port.sink = sink;
	port = (smlm_port_t){ .ctx = &f->port, .now = now, .alarm = alarm,
	    .trace = sink != NULL ? take : NULL, .poll = port_poll,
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
fixture_init(smlm_unit_t *unit, fixture_t *f, uint32_t options)
{
	fixture_with(unit, f, (smlm_config_t){ .options = options }, NULL);
}

static void
fixture_free(fixture_t *f)
{
	free(f->normal);
	free(f->fast);
}

/* The bytes of the heap every process of these tests has. */
#define	HEAP_BYTES	64

/* The class of process p, entered at entry. */
static smlm_class_t
class_of(const smlm_process_vector_t *p, uint32_t entry)
{
	return ((smlm_class_t){ .entry = entry,
	    .stack_bytes = p->stack_words * (uint32_t)sizeof(uint32_t),
	    .heap_space_bytes = HEAP_BYTES, SMLM_STARTS(1) });
}

/* The image of program v with count classes, in memory of its own. */
static image_t
image_of(const smlm_vector_t *v, const smlm_class_t *classes, size_t count)
{
	image_t image;

	image.bytes = smlm_unit_alloc(SMLM_SAMPLE_MAX);
	image.size = smlm_sample_app(v->code, v->code_bytes, v->table,
	    v->table_bytes, classes, count, image.bytes);
	return (image);
}

/* Loads image into the next slot. */
static smlm_err
load(fixture_t *f, const image_t *image)
{
	smlm_image_t host = { .bytes = image->bytes, .size = image->size };

	return (smlm_load(f->e, &host, NULL, NULL));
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

	return (smlm_engine_ended(f->e, slot, 0, &end, &stack) &&
	    end.result == SMLM_ISA_RESULT_RETURNED && end.words == 1 &&
	    stack[0] == value);
}

/* Whether the process of slot has ended. */
static bool
ended(const fixture_t *f, uint32_t slot)
{
	const uint32_t *stack;
	smlm_call_t end;

	return (smlm_engine_ended(f->e, slot, 0, &end, &stack));
}

/* The image of the yield program as an app's, returning value. */
static image_t
app_image_with(uint32_t value, const smlm_class_t *classes, size_t count)
{
	smlm_asm_t p = { .size = 0 };
	const smlm_vector_t v = smlm_vector_yield_app(&p, value);

	return (image_of(&v, classes, count));
}

/* The same with the class of the yield process. */
static image_t
app_image(uint32_t value)
{
	const smlm_class_t c = class_of(yield_process(),
	    yield_process()->entry);

	return (app_image_with(value, &c, 1));
}

/* The fuel the yield body spends from its start to its RET, in *cost. */
static void
yield_cost(smlm_unit_t *unit, uint32_t *cost)
{
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	*cost = r.spent;
	fixture_free(&f);
	free(image.bytes);
}

/*
 * An image of three classes: each has its process in a slot of its own before
 * the start, the stacks lie apart, and every process comes to its end.
 */
static void
test_several_classes(smlm_unit_t *unit)
{
	smlm_class_t classes[3];
	const uint32_t *stack, *before = NULL;
	smlm_call_t end;
	fixture_t f;
	image_t image;

	for (uint32_t p = 0; p < 3; p++) {
		classes[p] = class_of(yield_process(), yield_process()->entry);
		classes[p].stack_bytes += 4 * p;
	}
	fixture_init(unit, &f, 0);
	image = app_image_with(7, classes, 3);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(f.e, 0), 3);
	/* A process without its place would stop the engine, not the case. */
	for (uint32_t p = 0; p < 3; p++)
		SMLM_CHECK(unit, !smlm_engine_ended(f.e, 0, p, &end, &stack));
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_run(f.e, 1000, SMLM_NEVER).reason,
	    SMLM_RUN_IDLE);
	for (uint32_t p = 0; p < 3; p++) {
		SMLM_CHECK(unit, smlm_engine_ended(f.e, 0, p, &end, &stack));
		SMLM_CHECK(unit, end.result == SMLM_ISA_RESULT_RETURNED &&
		    end.words == 1 && stack[0] == 7);
		SMLM_CHECK(unit, before == NULL ||
		    stack >= before + classes[p - 1].stack_bytes / 4);
		before = stack;
	}
	SMLM_CHECK(unit, !smlm_engine_ended(f.e, 0, 3, &end, &stack));
	fixture_free(&f);
	free(image.bytes);
}

/*
 * Whether the engine reports the app of test_classes_of_slots in state app,
 * with each of its five processes in state process: two of the image's second
 * class and three of its third.  Nothing is told of what there is not.
 */
static bool
tells(const fixture_t *f, uint32_t app, uint32_t process)
{
	const smlm_app_id_t only = { .number = 1 }, other = { .number = 2 };
	smlm_app_health_t a = { .state = 0 };
	smlm_process_health_t p;

	if (!smlm_health_app(f->e, only, &a) || a.state != app ||
	    a.processes != 5 || smlm_health_app(f->e, other, &a) ||
	    smlm_health_process(f->e, only, 5, &p) ||
	    smlm_health_process(f->e, other, 0, &p))
		return (false);
	for (uint32_t i = 0; i < 5; i++)
		if (!smlm_health_process(f->e, only, i, &p) ||
		    p.state != process || p.class_index != (i < 2 ? 1 : 2) ||
		    p.restarts != 0 || p.fault != NULL ||
		    p.end != (process == SMLM_PROCESS_LIVE ? SMLM_END_NONE :
		    SMLM_END_RETURNED))
			return (false);
	return (true);
}

/*
 * Classes of several slots: the started ones have their processes numbered
 * first, each in a block of its class's memory, and all run to their ends; the
 * slots of the spawned one are reserved, and the scheduler has none of them.
 */
static void
test_classes_of_slots(smlm_unit_t *unit)
{
	const uint32_t entry = yield_process()->entry;
	smlm_class_t classes[] = {
		class_of(yield_process(), entry),
		class_of(yield_process(), entry),
		class_of(yield_process(), entry),
	};
	const smlm_sched_rotation_t *rotation;
	const uint8_t *arena;
	const uint32_t *stack;
	smlm_container_t container;
	smlm_process_block_t b;
	smlm_sections_t sections;
	smlm_demand_t demand;
	smlm_call_t end;
	size_t stride;
	fixture_t f;
	image_t image;

	/* A spawned class of three slots, then two classes of processes. */
	classes[0].start = 0;
	classes[0].slots = 3;
	classes[0].memory = SMLM_IMAGE_PROCESS_MEMORY_FAST;
	classes[1].start = classes[1].slots = 2;
	classes[2].start = classes[2].slots = 3;
	classes[2].memory = SMLM_IMAGE_PROCESS_MEMORY_FAST;
	SMLM_CHECK(unit, smlm_process_block(&classes[0], 0, &b));
	stride = (b.bytes + SMLM_ARENA_ALIGN - 1) / SMLM_ARENA_ALIGN *
	    SMLM_ARENA_ALIGN;

	fixture_init(unit, &f, 0);
	image = app_image_with(7, classes, 3);
	SMLM_CHECK_EQ(unit, smlm_container_read(image.bytes, image.size,
	    &container), SMLM_CONTAINER_ACCEPTED);
	sections = smlm_image_sections(&container);
	SMLM_CHECK_EQ(unit, smlm_load_demand(&sections, &demand), SMLM_OK);
	SMLM_CHECK(unit, demand.fast == 6 * stride);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(f.e, 0), 5);
	SMLM_CHECK(unit, tells(&f, SMLM_APP_ADMITTED, SMLM_PROCESS_LIVE));
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	SMLM_CHECK(unit, tells(&f, SMLM_APP_RUNNING, SMLM_PROCESS_LIVE));
	rotation = &smlm_engine_scheduler(f.e)->apps[0].slots;
	SMLM_CHECK_EQ(unit, rotation->count, 5);
	SMLM_CHECK_EQ(unit, rotation->ready_count, 5);
	SMLM_CHECK_EQ(unit, rotation->ready[0], 0x1F);
	SMLM_CHECK_EQ(unit, smlm_run(f.e, 1000, SMLM_NEVER).reason,
	    SMLM_RUN_IDLE);
	/* The blocks of the spawned class are the first of the FAST arena. */
	arena = f.fast + 3 * stride + b.stack_at;
	for (uint32_t p = 0; p < 5; p++) {
		SMLM_CHECK(unit, smlm_engine_ended(f.e, 0, p, &end, &stack));
		SMLM_CHECK(unit, end.result == SMLM_ISA_RESULT_RETURNED &&
		    end.words == 1 && stack[0] == 7);
		if (p >= 2)
			SMLM_CHECK(unit, (const uint8_t *)stack ==
			    arena + (p - 2) * stride);
		else
			SMLM_CHECK(unit, (const uint8_t *)stack > f.normal &&
			    (const uint8_t *)stack < f.normal + ARENA_BYTES);
	}
	SMLM_CHECK(unit, !smlm_engine_ended(f.e, 0, 5, &end, &stack));
	SMLM_CHECK(unit, tells(&f, SMLM_APP_STOPPED, SMLM_PROCESS_STOPPED));
	fixture_free(&f);
	free(image.bytes);
}

/*
 * An app of spawned classes alone has no process to run: it is loaded, and the
 * engine is idle.
 */
static void
test_spawned_alone(smlm_unit_t *unit)
{
	smlm_class_t c = class_of(yield_process(), yield_process()->entry);
	smlm_result_t r;
	fixture_t f;
	image_t image;

	c.start = 0;
	c.slots = 2;
	fixture_init(unit, &f, 0);
	image = app_image_with(7, &c, 1);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_engine_processes(f.e, 0), 0);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, 0);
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
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, 0);
	SMLM_CHECK(unit, r.wake == SMLM_NEVER);
	SMLM_CHECK(unit, !ended(&f, 0));

	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	/* A started engine takes no further app, and starts once. */
	SMLM_CHECK_EQ(unit, load(&f, &image),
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
	uint32_t grant, runs, total, uncut;
	smlm_result_t r;
	fixture_t f;
	image_t image;

	uncut = 0;
	yield_cost(unit, &uncut);
	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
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
			SMLM_CHECK(unit, !ended(&f, 0) ||
			    r.needed == CLEANUP_ALONE);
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
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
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
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	f.port.readings[0] = 60;
	f.port.readings[1] = 60;
	f.port.readings[2] = 100;
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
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
 * app whose image has no process class has no process and is never run.
 */
static void
test_two_apps(smlm_unit_t *unit)
{
	image_t first, second, idle;
	smlm_result_t r;
	fixture_t f;

	first = app_image(7);
	second = app_image(9);
	for (uint32_t options = 0; options <= SMLM_OPTION_SINGLE_STEP;
	    options += SMLM_OPTION_SINGLE_STEP) {
		fixture_init(unit, &f, options);
		SMLM_CHECK_EQ(unit, load(&f, &first), SMLM_OK);
		SMLM_CHECK_EQ(unit, load(&f, &second), SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
		r = smlm_run(f.e, 1000, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
		SMLM_CHECK(unit, returned(&f, 0, 7));
		SMLM_CHECK(unit, returned(&f, 1, 9));
		fixture_free(&f);
	}

	fixture_init(unit, &f, 0);
	idle = app_image_with(7, NULL, 0);
	SMLM_CHECK_EQ(unit, load(&f, &idle), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, 0);
	fixture_free(&f);
	free(idle.bytes);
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
	smlm_class_t classes[2];
	fixture_t f;
	image_t image;

	classes[0] = class_of(p, p->entry + 1);
	classes[1] = class_of(p, p->entry);
	classes[1].stack_bytes = 0;
	fixture_init(unit, &f, 0);
	for (size_t i = 0; i < 2; i++) {
		image = app_image_with(7, &classes[i], 1);
		SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_ERR_IMAGE);
		SMLM_CHECK(unit, smlm_engine_app(f.e, 0) == NULL);
		free(image.bytes);
	}
	fixture_free(&f);
}

/*
 * A stop the port's poll() requests is found by that poll (port.poll): here at
 * the first poll after the YIELD's unit, which the run returns at, the body not
 * ended.  poll() was handed every poll's spent figure, 0 first.
 */
static void
test_poll_requests_stop(smlm_unit_t *unit)
{
	smlm_result_t r;
	fixture_t f;
	image_t image;

	fixture_init(unit, &f, 0);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	f.port.poll_stop = 1;
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_STOP);
	SMLM_CHECK(unit, r.spent > 0 && r.wake == 0);
	SMLM_CHECK_EQ(unit, f.port.polls, 2);
	SMLM_CHECK(unit, !ended(&f, 0));
	fixture_free(&f);
	free(image.bytes);
}

/* A record as the test expects it: its kind, fuel count and fields. */
typedef struct {
	smlm_trace_kind_t	 kind;
	uint64_t		 fuel;
	uint64_t		 v[4];
	const smlm_event_t	*event;
} want_t;

#define FIELD(rec, L, N)	smlm_trace_field((rec),			\
	SMLM_TRACE_##L##_##N##_OFFSET, SMLM_TRACE_##L##_##N##_SIZE)

/*
 * The fields of rec the test compares, in its kind's order, into v; of
 * init, those the fixture sets apart from its constants.
 */
static void
fields(const smlm_trace_record_t *rec, uint64_t v[4])
{
	switch (rec->kind) {
	case SMLM_TRACE_KIND_INIT:
		v[0] = FIELD(rec, INIT, TICK_HZ);
		v[1] = FIELD(rec, INIT, PERIOD);
		v[2] = FIELD(rec, INIT, QUEUES);
		v[3] = FIELD(rec, INIT, ARENA_CLASSES);
		break;
	case SMLM_TRACE_KIND_RESULT:
		v[0] = FIELD(rec, RESULT, CODE);
		v[1] = FIELD(rec, RESULT, ENTRY);
		v[2] = FIELD(rec, RESULT, RULE);
		v[3] = FIELD(rec, RESULT, PLACE);
		break;
	case SMLM_TRACE_KIND_RUN:
		v[0] = FIELD(rec, RUN, FUEL);
		v[1] = FIELD(rec, RUN, DEADLINE);
		break;
	case SMLM_TRACE_KIND_OBSERVE:
		v[0] = FIELD(rec, OBSERVE, CLOCK);
		break;
	case SMLM_TRACE_KIND_ADMIT:
		v[0] = FIELD(rec, ADMIT, QUEUE);
		v[1] = FIELD(rec, ADMIT, COUNT);
		break;
	case SMLM_TRACE_KIND_RECORD:
		v[0] = FIELD(rec, RECORD, QUEUE);
		break;
	case SMLM_TRACE_KIND_STOP:
		v[0] = FIELD(rec, STOP, SPENT);
		break;
	case SMLM_TRACE_KIND_RETURN:
		v[0] = FIELD(rec, RETURN, REASON);
		v[1] = FIELD(rec, RETURN, SPENT);
		v[2] = FIELD(rec, RETURN, NEEDED);
		v[3] = FIELD(rec, RETURN, WAKE);
		break;
	case SMLM_TRACE_KIND_PERIOD:
		v[0] = FIELD(rec, PERIOD, PERIOD);
		break;
	case SMLM_TRACE_KIND_ROUND:
		v[0] = FIELD(rec, ROUND, FIRST);
		break;
	case SMLM_TRACE_KIND_VERDICT:
		v[0] = FIELD(rec, VERDICT, APP);
		v[1] = FIELD(rec, VERDICT, VERDICT);
		break;
	case SMLM_TRACE_KIND_DISPATCH:
		v[0] = FIELD(rec, DISPATCH, OWNER);
		v[1] = FIELD(rec, DISPATCH, WORKER);
		v[2] = FIELD(rec, DISPATCH, CREDIT);
		break;
	case SMLM_TRACE_KIND_PASS:
		v[0] = FIELD(rec, PASS, WORKER);
		break;
	case SMLM_TRACE_KIND_TURN_END:
		v[0] = FIELD(rec, TURN_END, CAUSE);
		v[1] = FIELD(rec, TURN_END, CREDIT);
		break;
	case SMLM_TRACE_KIND_LOAD:
	case SMLM_TRACE_KIND_ENTRY:
	case SMLM_TRACE_KIND_POLICY_ITEM:
	case SMLM_TRACE_KIND_STORAGE:
	case SMLM_TRACE_KIND_LEFT_OUT:
	case SMLM_TRACE_KIND_START:
	case SMLM_TRACE_KIND_STOP_APP:
	case SMLM_TRACE_KIND_TRANCHE:
	case SMLM_TRACE_KIND_OVERFLOW:
		break;
	}
}

static uint64_t
required(void *ctx SMLM_UNUSED, const uint8_t *init SMLM_UNUSED)
{
	return (0);
}

/* Starts reading sink's trace as a replaying engine of this build would. */
static void
start_reading(smlm_trace_reader_t *r, const sink_t *sink)
{
	static const smlm_trace_limits_t limits = { .bytes = UINT64_MAX,
	    .records = UINT64_MAX, .memory = UINT64_MAX, .fuel = UINT64_MAX,
	    .loads = UINT64_MAX };
	const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t), .required = required };

	smlm_trace_reader_init(r, SMLM_TRACE_MODE_TRACE, sink->bytes,
	    sink->used, &limits, &engine);
}

/*
 * Reads sink's trace with the reader of spec/trace's grammar, checking that
 * it holds exactly the count records of want, in order, and reads as
 * complete.
 */
static void
check_trace(smlm_unit_t *unit, const sink_t *sink, const want_t *want,
    size_t count)
{
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	size_t i = 0;

	start_reading(&r, sink);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD) {
		uint64_t v[4] = { 0 };

		SMLM_CHECK(unit, i < count);
		fields(&rec, v);
		SMLM_CHECK_EQ(unit, rec.kind, want[i].kind);
		SMLM_CHECK(unit, rec.fuel == want[i].fuel);
		for (size_t j = 0; j < 4; j++)
			SMLM_CHECK(unit, v[j] == want[i].v[j]);
		if (want[i].event != NULL)
			SMLM_CHECK(unit, memcmp(rec.payload +
			    SMLM_TRACE_RECORD_EVENT_OFFSET, want[i].event,
			    sizeof(smlm_event_t)) == 0);
		i++;
	}
	SMLM_CHECK_EQ(unit, r.status, SMLM_TRACE_STATUS_COMPLETE);
	SMLM_CHECK(unit, i == count);
}

/* An expected record, and an expected record of queue 0 holding event. */
#define W(kind, fuel, ...)	{ (kind), (fuel), { __VA_ARGS__ }, NULL }
#define E(fuel, event)		{ SMLM_TRACE_KIND_RECORD, (fuel), { 0 }, (event) }

static const smlm_event_t events[] = {
	{ .kind = 0x11121314u, .value = 0x15161718u },
	{ .kind = 0x21222324u, .value = 0x25262728u },
	{ .kind = 0x31323334u, .value = 0x35363738u },
};

/*
 * The traced scenario: the yield body as app 0 of an engine with one queue
 * and a period of 10 ticks, two records posted before its one run and a
 * third at its second clock reading, which enters period 2.
 */
static void
traced_run(smlm_unit_t *unit, sink_t *sink, smlm_result_t *r,
    bool *returned_7)
{
	fixture_t f;
	image_t image;

	fixture_with(unit, &f, (smlm_config_t){ .period = 10, .queues = 1,
	    .queue_records = 4 }, sink);
	f.port.readings[0] = 5;
	f.port.readings[1] = 25;
	f.port.readings[2] = 25;
	f.port.readings[3] = 25;
	f.port.post_at = 2;
	f.port.posted = events[2];
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	SMLM_CHECK(unit, smlm_post_isr(f.e, 0, &events[0]));
	SMLM_CHECK(unit, smlm_post_isr(f.e, 0, &events[1]));
	*r = smlm_run(f.e, 1000, SMLM_NEVER);
	*returned_7 = returned(&f, 0, 7);
	fixture_free(&f);
	free(image.bytes);
}

/*
 * The trace of the traced scenario, whose first unit spent s1 and whose run
 * spent total: what each record holds and the fuel count it was written at.
 */
static void
check_scenario(smlm_unit_t *unit, const sink_t *sink, uint64_t s1,
    uint64_t total)
{
	const uint64_t q = SMLM_ISA_TURN_SIZE;
	const want_t want[] = {
		W(SMLM_TRACE_KIND_INIT, 0, 1000000, 10, 1,
		    1u << SMLM_MEMORY_FAST | 1u << SMLM_MEMORY_NORMAL),
		W(SMLM_TRACE_KIND_RESULT, 0, SMLM_OK, 0),
		W(SMLM_TRACE_KIND_START, 0, 0),
		W(SMLM_TRACE_KIND_RESULT, 0, SMLM_OK, 0),
		W(SMLM_TRACE_KIND_RUN, 0, 1000, SMLM_NEVER),
		W(SMLM_TRACE_KIND_OBSERVE, 0, 5),
		W(SMLM_TRACE_KIND_ADMIT, 0, 0, 2),
		E(0, &events[0]),
		E(0, &events[1]),
		W(SMLM_TRACE_KIND_ROUND, 0, 0),
		W(SMLM_TRACE_KIND_DISPATCH, 0, 0, 0, q),
		W(SMLM_TRACE_KIND_OBSERVE, s1, 25),
		W(SMLM_TRACE_KIND_PERIOD, s1, 2),
		W(SMLM_TRACE_KIND_ADMIT, s1, 0, 1),
		E(s1, &events[2]),
		W(SMLM_TRACE_KIND_TURN_END, s1,
		    SMLM_TRACE_TURN_END_CAUSE_YIELD, q - s1),
		W(SMLM_TRACE_KIND_DISPATCH, s1, 0, 0, q - s1),
		W(SMLM_TRACE_KIND_OBSERVE, total, 25),
		W(SMLM_TRACE_KIND_TURN_END, total,
		    SMLM_TRACE_TURN_END_CAUSE_NO_WORKER, q - total),
		W(SMLM_TRACE_KIND_VERDICT, total, 0,
		    SMLM_TRACE_VERDICT_VERDICT_NO_READY_PROCESS),
		W(SMLM_TRACE_KIND_RETURN, total, SMLM_RUN_IDLE, total, 0,
		    SMLM_NEVER),
	};

	check_trace(unit, sink, want, sizeof(want) / sizeof(want[0]));
}

/*
 * The engine writes each record of the dispatch trace at its moment:
 * init and start with their results, the run, each
 * observation's reading, the period it enters and what it admits, and the
 * scheduler's round, dispatches, turn ends and verdict, then the return.
 * The first unit, to the YIELD, spends s1 and the run total; both are read
 * from the trace's fuel counts and checked against what the run returned.
 */
static void
test_trace_records(smlm_unit_t *unit)
{
	sink_t *sink = smlm_unit_alloc(sizeof(*sink));
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	uint64_t s1 = 0, total;
	uint32_t observations = 0;
	smlm_result_t res;
	bool done;

	*sink = (sink_t){ .cap = SINK_BYTES };
	traced_run(unit, sink, &res, &done);
	SMLM_CHECK(unit, done);
	SMLM_CHECK_EQ(unit, res.reason, SMLM_RUN_IDLE);
	total = res.spent;
	/* s1 is the fuel count of the second observation, at the YIELD. */
	start_reading(&r, sink);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD)
		if (rec.kind == SMLM_TRACE_KIND_OBSERVE && ++observations == 2)
			s1 = rec.fuel;
	SMLM_CHECK(unit, s1 > 0 && s1 < total &&
	    SMLM_ISA_TURN_SIZE - s1 >= SMLM_ISA_MAXSTEP);
	check_scenario(unit, sink, s1, total);
	free(sink);
}

/*
 * Writing a trace changes no decision: the traced run returns the same
 * and leaves the body ended the same with no sink, with one that takes
 * every record, and with one that fills after a few, whose trace reads as
 * partial.  A stop requested through poll() is an intake: its spent figure
 * is in the stop record, which the return follows.
 */
static void
test_trace_changes_nothing(smlm_unit_t *unit)
{
	sink_t *sink = smlm_unit_alloc(sizeof(*sink));
	smlm_result_t bare, full, cut;
	bool bare_done, full_done, cut_done;
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	uint64_t stopped = 0;

	traced_run(unit, NULL, &bare, &bare_done);
	*sink = (sink_t){ .cap = SINK_BYTES };
	traced_run(unit, sink, &full, &full_done);
	*sink = (sink_t){ .cap = 200 };
	traced_run(unit, sink, &cut, &cut_done);
	SMLM_CHECK(unit, memcmp(&bare, &full, sizeof(bare)) == 0);
	SMLM_CHECK(unit, memcmp(&bare, &cut, sizeof(bare)) == 0);
	SMLM_CHECK(unit, bare_done && full_done && cut_done);
	start_reading(&r, sink);
	while (smlm_trace_next(&r, &rec) == SMLM_TRACE_STATUS_RECORD)
		;
	SMLM_CHECK_EQ(unit, r.status, SMLM_TRACE_STATUS_PARTIAL);

	/* A stop at the poll after the first unit, from the port's poll(). */
	{
		image_t image = app_image(7);
		smlm_result_t res;
		fixture_t f;

		*sink = (sink_t){ .cap = SINK_BYTES };
		fixture_with(unit, &f, (smlm_config_t){ 0 }, sink);
		SMLM_CHECK_EQ(unit, load(&f, &image),
		    SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
		f.port.poll_stop = 1;
		res = smlm_run(f.e, 1000, SMLM_NEVER);
		SMLM_CHECK_EQ(unit, res.reason, SMLM_RUN_STOP);
		start_reading(&r, sink);
		while (smlm_trace_next(&r, &rec) ==
		    SMLM_TRACE_STATUS_RECORD) {
			if (rec.kind == SMLM_TRACE_KIND_STOP)
				stopped = FIELD(&rec, STOP, SPENT);
			if (rec.kind == SMLM_TRACE_KIND_RETURN)
				SMLM_CHECK(unit, FIELD(&rec, RETURN,
				    REASON) == SMLM_RUN_STOP);
		}
		SMLM_CHECK_EQ(unit, r.status, SMLM_TRACE_STATUS_COMPLETE);
		SMLM_CHECK(unit, stopped == res.spent);
		fixture_free(&f);
		free(image.bytes);
	}
	free(sink);
}

#ifdef SMLM_WORKER_DOUBLE
/*
 * What the engine of this build calls in place of the interpreter: the
 * interpreter, with one poll more after poll_after fuel of a call (0 for
 * none), where a call could go on, through the reader that the engine lent.
 */
static uint32_t poll_after;

/* The engine's reader for a call that goes on after before fuel of it. */
typedef struct {
	const smlm_stop_reader_t	*stop;
	uint32_t			 before;
} later_reader_t;

static void
later_poll(void *ctx, smlm_fuel_t spent)
{
	const later_reader_t *later = ctx;

	later->stop->observer(later->stop->ctx,
	    smlm_fuel(later->before + spent.raw));
}

smlm_call_t	smlm_worker_double(smlm_process_t *process,
    smlm_fuel_t quantum, const smlm_stop_reader_t *stop);

smlm_call_t
smlm_worker_double(smlm_process_t *process, smlm_fuel_t quantum,
    const smlm_stop_reader_t *stop)
{
	smlm_call_t got;
	smlm_stop_reader_t later;
	uint32_t left;

	if (poll_after == 0 || quantum.raw <= poll_after)
		return (smlm_interpret(process, quantum, stop));
	/* Neither part asks for another turn: each knows its own fuel alone. */
	later = *stop;
	later.turns = NULL;
	got = smlm_interpret(process, smlm_fuel(poll_after), &later);
	left = quantum.raw - poll_after + got.left.raw;
	if (got.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
	    got.needed.raw <= left) {
		if (left != quantum.raw && smlm_stop_poll(stop,
		    smlm_fuel(quantum.raw - left)))
			return ((smlm_call_t){
			    .result = SMLM_ISA_RESULT_STOPPED,
			    .left = smlm_fuel(left) });
		later = *stop;
		later.turns = NULL;
		if (!smlm_stop_unobserved(stop)) {
			later.observer = later_poll;
			later.ctx = &(later_reader_t){ .stop = stop,
			    .before = quantum.raw - left };
		}
		return (smlm_interpret(process, smlm_fuel(left), &later));
	}
	got.left = smlm_fuel(left);
	return (got);
}

/*
 * A worker that its own poll stops, here after the LI of the body: the port
 * is told what the run has spent there, the run returns STOP with that
 * unit committed and nothing else done, the clock not read again, the trace
 * holds the stop at that fuel, and the request is consumed.  The next run
 * goes on with the turn and spends the rest of what an uncut run spends.
 */
static void
test_worker_stopped(smlm_unit_t *unit)
{
	sink_t *sink = smlm_unit_alloc(sizeof(*sink));
	smlm_trace_reader_t reader;
	smlm_trace_record_t rec;
	smlm_result_t r;
	fixture_t f;
	image_t image;
	uint64_t at = 0, spent = 0;
	uint32_t stops = 0, uncut = 0;

	yield_cost(unit, &uncut);
	*sink = (sink_t){ .cap = SINK_BYTES };
	fixture_with(unit, &f, (smlm_config_t){ 0 }, sink);
	image = app_image(7);
	SMLM_CHECK_EQ(unit, load(&f, &image), SMLM_OK);
	SMLM_CHECK_EQ(unit, smlm_start(f.e), SMLM_OK);
	poll_after = 1;
	f.port.poll_stop = 1;
	r = smlm_run(f.e, 1000, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_STOP);
	SMLM_CHECK_EQ(unit, r.spent, 1);
	SMLM_CHECK(unit, r.wake == 0 && !ended(&f, 0));
	SMLM_CHECK_EQ(unit, f.port.polls, 2);
	SMLM_CHECK_EQ(unit, f.port.reads, 1);
	start_reading(&reader, sink);
	while (smlm_trace_next(&reader, &rec) == SMLM_TRACE_STATUS_RECORD)
		if (rec.kind == SMLM_TRACE_KIND_STOP) {
			stops++;
			at = rec.fuel;
			spent = FIELD(&rec, STOP, SPENT);
		}
	SMLM_CHECK(unit, stops == 1 && at == 1 && spent == 1);

	r = smlm_run(f.e, 1000, SMLM_NEVER);
	poll_after = 0;
	SMLM_CHECK_EQ(unit, r.reason, SMLM_RUN_IDLE);
	SMLM_CHECK_EQ(unit, r.spent, uncut - 1);
	SMLM_CHECK(unit, returned(&f, 0, 7));
	fixture_free(&f);
	free(image.bytes);
	free(sink);
}
#endif

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_runs_after_start),
	SMLM_UNIT_CASE(test_several_classes),
	SMLM_UNIT_CASE(test_classes_of_slots),
	SMLM_UNIT_CASE(test_spawned_alone),
	SMLM_UNIT_CASE(test_grants_preempt),
	SMLM_UNIT_CASE(test_stop),
	SMLM_UNIT_CASE(test_deadline),
	SMLM_UNIT_CASE(test_two_apps),
	SMLM_UNIT_CASE(test_body_refused),
	SMLM_UNIT_CASE(test_poll_requests_stop),
	SMLM_UNIT_CASE(test_trace_records),
	SMLM_UNIT_CASE(test_trace_changes_nothing),
#ifdef SMLM_WORKER_DOUBLE
	SMLM_UNIT_CASE(test_worker_stopped),
#endif
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
