/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm's reading of a schedule into a plan (schedule.h).
 *
 * walk() reads the schedule with the runtime's reader of its form, in the
 * schedule mode, and hands each checked record to take(), which counts it
 * into the plan and, once the plan's arrays exist, stores it there.  The
 * first walk counts and the second fills arrays of exactly the counts the
 * first found; the reader is a function of the bytes, so both walks see
 * the same records, and take() refuses to store past an array regardless.
 */

#include <assert.h>
#include <stdckdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "schedule.h"
#include "smlm_image.h"
#include "smlm_trace.h"

/* One walk's place in the plan: the counts so far and the open admit. */
typedef struct walk {
	schedule_t	*s;		/* arrays NULL while counting */
	size_t		 calls;
	size_t		 intakes;
	size_t		 events;
	uint32_t	 admit;		/* sequence number of the last admit */
	uint64_t	 records;	/* records read */
} walk_t;

static uint64_t			 required(void *ctx, const uint8_t *init);
static schedule_verdict_t	 take(walk_t *w,
				    const smlm_trace_record_t *rec);
static schedule_verdict_t	 walk(smlm_trace_either_t *r,
				    const uint8_t *bytes, size_t size,
				    const schedule_limits_t *limits,
				    walk_t *w);

bool
schedule_arenas(const smlm_config_t *cfg, uint32_t classes,
    smlm_arena_t arenas[3], size_t *count)
{
	*count = 0;
	for (smlm_memory_class c = SMLM_MEMORY_FAST; c <= SMLM_MEMORY_DMA; c++)
		if ((classes & (1u << c)) != 0)
			arenas[(*count)++] = (smlm_arena_t){ .memory_class = c };
	return (smlm_size_arenas(arenas, *count, cfg) == SMLM_OK);
}

/*
 * The reader's measure of init against the memory limit: the arenas smlm
 * would allocate for it, together; UINT64_MAX when they cannot be sized.
 */
static uint64_t
required(void *ctx, const uint8_t *init)
{
	smlm_config_t cfg;
	uint32_t tick_hz, classes;
	smlm_arena_t arenas[3];
	size_t count;
	uint64_t sum;

	(void)ctx;
	smlm_trace_init_config(init, &cfg, &tick_hz, &classes);
	if (!schedule_arenas(&cfg, classes, arenas, &count))
		return (UINT64_MAX);
	sum = 0;
	for (size_t i = 0; i < count; i++)
		if (ckd_add(&sum, sum, (uint64_t)arenas[i].bytes))
			return (UINT64_MAX);
	return (sum);
}

/*
 * Counts one checked record into the plan and, when the plan has its
 * arrays, stores it.  A call closes the intakes of the call before it.
 */
static schedule_verdict_t
take(walk_t *w, const smlm_trace_record_t *rec)
{
	schedule_t *s = w->s;
	const bool fill = s->calls != NULL;
	schedule_call_t call = { .sequence = rec->sequence };
	smlm_posix_intake_t intake = { .kind = 0 };
	schedule_origin_t origin = { .sequence = rec->sequence };

	w->records = (uint64_t)rec->sequence + 1;
	switch (rec->kind) {
	case SMLM_TRACE_KIND_INIT:
		smlm_trace_init_config(rec->payload, &s->config, &s->tick_hz,
		    &s->arena_classes);
		return ((schedule_verdict_t){ .kind = SCHEDULE_READ });
	case SMLM_TRACE_KIND_LOAD:
	case SMLM_TRACE_KIND_STOP_APP:
		return ((schedule_verdict_t){ .kind = SCHEDULE_APPS,
		    .sequence = rec->sequence, .record = rec->kind });
	case SMLM_TRACE_KIND_START:
		call.kind = SCHEDULE_START;
		break;
	case SMLM_TRACE_KIND_RUN:
		call.kind = SCHEDULE_RUN;
		call.fuel = (uint32_t)smlm_trace_field(rec,
		    SMLM_TRACE_RUN_FUEL_OFFSET, SMLM_TRACE_RUN_FUEL_SIZE);
		call.deadline = smlm_trace_field(rec,
		    SMLM_TRACE_RUN_DEADLINE_OFFSET,
		    SMLM_TRACE_RUN_DEADLINE_SIZE);
		break;
	case SMLM_TRACE_KIND_ADMIT:
		w->admit = rec->sequence;
		return ((schedule_verdict_t){ .kind = SCHEDULE_READ });
	case SMLM_TRACE_KIND_OBSERVE:
		intake.kind = SMLM_POSIX_OBSERVE;
		intake.value = smlm_trace_field(rec,
		    SMLM_TRACE_OBSERVE_CLOCK_OFFSET,
		    SMLM_TRACE_OBSERVE_CLOCK_SIZE);
		break;
	case SMLM_TRACE_KIND_RECORD:
		intake.kind = SMLM_POSIX_POST;
		intake.queue = (uint32_t)smlm_trace_field(rec,
		    SMLM_TRACE_RECORD_QUEUE_OFFSET,
		    SMLM_TRACE_RECORD_QUEUE_SIZE);
		origin.admit = w->admit;
		if (fill) {
			if (w->events >= s->event_count)
				abort();
			/*
			 * The reader checked that the record carries exactly
			 * init's event_bytes, which is sizeof(smlm_event_t):
			 * the writer copies the event so (trace_writer.c).
			 */
			memcpy(&s->events[w->events],
			    rec->payload + SMLM_TRACE_RECORD_EVENT_OFFSET,
			    sizeof(smlm_event_t));
			intake.event = &s->events[w->events];
		}
		w->events++;
		break;
	case SMLM_TRACE_KIND_STOP:
		intake.kind = SMLM_POSIX_STOP;
		intake.value = smlm_trace_field(rec,
		    SMLM_TRACE_STOP_SPENT_OFFSET, SMLM_TRACE_STOP_SPENT_SIZE);
		break;
	case SMLM_TRACE_KIND_RESULT:
	case SMLM_TRACE_KIND_RETURN:
	case SMLM_TRACE_KIND_PERIOD:
	case SMLM_TRACE_KIND_ROUND:
	case SMLM_TRACE_KIND_VERDICT:
	case SMLM_TRACE_KIND_DISPATCH:
	case SMLM_TRACE_KIND_PASS:
	case SMLM_TRACE_KIND_TURN_END:
	case SMLM_TRACE_KIND_TRANCHE:
	case SMLM_TRACE_KIND_LEFT_OUT:
	case SMLM_TRACE_KIND_OVERFLOW:
	case SMLM_TRACE_KIND_ENTRY:
	case SMLM_TRACE_KIND_POLICY_ITEM:
	case SMLM_TRACE_KIND_STORAGE:
	default:
		/*
		 * The reader hands a schedule's input records alone, and what
		 * a load reads follows its load, at which the walk stops.
		 */
		fputs("smlm: the trace reader handed a record no schedule "
		    "has (a bug)\n", stderr);
		abort();
	}

	if (call.kind != 0) {
		if (fill) {
			if (w->calls >= s->call_count)
				abort();
			if (w->calls > 0)
				s->calls[w->calls - 1].intakes = w->intakes;
			s->calls[w->calls] = call;
		}
		w->calls++;
	} else {
		if (fill) {
			if (w->intakes >= s->intake_count)
				abort();
			s->intakes[w->intakes] = intake;
			s->origins[w->intakes] = origin;
		}
		w->intakes++;
	}
	return ((schedule_verdict_t){ .kind = SCHEDULE_READ });
}

/* Reads the whole schedule once, taking each record into w's plan. */
static schedule_verdict_t
walk(smlm_trace_either_t *r, const uint8_t *bytes, size_t size,
    const schedule_limits_t *limits, walk_t *w)
{
	const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t),
		.required = required,
	};
	smlm_trace_record_t rec;
	smlm_trace_status_t status;
	schedule_verdict_t v = { .kind = SCHEDULE_READ };

	smlm_trace_either_init(r, SMLM_TRACE_MODE_SCHEDULE, bytes, size,
	    &limits->trace, limits->line, &engine);
	while ((status = smlm_trace_either_next(r, &rec)) ==
	    SMLM_TRACE_STATUS_RECORD) {
		v = take(w, &rec);
		if (v.kind != SCHEDULE_READ)
			return (v);
	}
	if (status == SMLM_TRACE_STATUS_REFUSED) {
		v.kind = SCHEDULE_REFUSED;
		v.rule = smlm_trace_refusal(smlm_trace_either_reader(r),
		    &v.sequence);
	} else if (w->s->calls != NULL && w->calls > 0) {
		w->s->calls[w->calls - 1].intakes = w->intakes;
	}
	return (v);
}

schedule_verdict_t
schedule_read(const uint8_t *bytes, size_t size,
    const schedule_limits_t *limits, schedule_t *out)
{
	schedule_t s = { .calls = NULL };
	walk_t w = { .s = &s };
	schedule_verdict_t v;
	smlm_trace_either_t *r = malloc(sizeof(*r));

	*out = (schedule_t){ .calls = NULL };
	if (r == NULL)
		return ((schedule_verdict_t){ .kind = SCHEDULE_NO_MEMORY });
	v = walk(r, bytes, size, limits, &w);
	if (v.kind != SCHEDULE_READ) {
		free(r);
		return (v);
	}

	/* One more of each, so no array is empty: calloc(0) may give NULL. */
	s.call_count = w.calls;
	s.intake_count = w.intakes;
	s.event_count = w.events;
	s.calls = calloc(w.calls + 1, sizeof(s.calls[0]));
	s.intakes = calloc(w.intakes + 1, sizeof(s.intakes[0]));
	s.origins = calloc(w.intakes + 1, sizeof(s.origins[0]));
	s.events = calloc(w.events + 1, sizeof(s.events[0]));
	if (s.calls == NULL || s.intakes == NULL || s.origins == NULL ||
	    s.events == NULL) {
		free(r);
		schedule_free(&s);
		return ((schedule_verdict_t){ .kind = SCHEDULE_NO_MEMORY });
	}
	w = (walk_t){ .s = &s };
	v = walk(r, bytes, size, limits, &w);
	free(r);
	if (v.kind != SCHEDULE_READ || w.calls != s.call_count ||
	    w.intakes != s.intake_count || w.events != s.event_count)
		abort();	/* the same bytes, read again */
	s.records = w.records;
	*out = s;
	return (v);
}

void
schedule_free(schedule_t *s)
{
	free(s->calls);
	free(s->intakes);
	free(s->origins);
	free(s->events);
	*s = (schedule_t){ .calls = NULL };
}
