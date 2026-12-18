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

/* The form of a schedule's bytes, which schedule_read() takes from the first. */
typedef enum schedule_form {
	SCHEDULE_BINARY = 1,
	SCHEDULE_TEXT,
} schedule_form_t;

/* One walk's place in the plan: the counts so far and the open admit. */
typedef struct walk {
	schedule_t	*s;		/* arrays NULL while counting */
	size_t		 calls;
	size_t		 intakes;
	size_t		 events;
	uint32_t	 admit;		/* sequence number of the last admit */
	uint64_t	 records;	/* records read */
	size_t		 offset;	/* binary: where the next record starts */
} walk_t;

/* The storage of either reader, which is too large for a small stack. */
typedef union readers {
	smlm_trace_reader_t		binary;
	smlm_trace_text_reader_t	text;
} readers_t;

static void			 config_of(const uint8_t *init,
				    smlm_config_t *cfg, uint32_t *tick_hz,
				    uint32_t *classes);
static bool			 is_load(const uint8_t *bytes, size_t size,
				    schedule_form_t form, size_t offset,
				    uint32_t sequence);
static uint64_t			 required(void *ctx, const uint8_t *init);
static schedule_verdict_t	 take(walk_t *w,
				    const smlm_trace_record_t *rec);
static schedule_verdict_t	 walk(readers_t *r, const uint8_t *bytes,
				    size_t size, schedule_form_t form,
				    const schedule_limits_t *limits,
				    walk_t *w);

/*
 * Init's member of the configuration, at its width: the writer copies
 * every member of smlm_config_t into init (trace_writer.c), and this reads
 * each back.
 */
#define	CONFIG_FIELD(rec, cfg, member, NAME)				\
	do {								\
		static_assert(sizeof((cfg)->member) ==			\
		    SMLM_TRACE_INIT_##NAME##_SIZE, #member "'s width");	\
		(cfg)->member = (typeof((cfg)->member))		\
		    smlm_trace_field((rec), SMLM_TRACE_INIT_##NAME##_OFFSET,	\
		    SMLM_TRACE_INIT_##NAME##_SIZE);			\
	} while (0)

/* The configuration, tick rate and arena classes of init's payload. */
static void
config_of(const uint8_t *init, smlm_config_t *cfg, uint32_t *tick_hz,
    uint32_t *classes)
{
	const smlm_trace_record_t rec = { .payload = init,
	    .length = SMLM_TRACE_INIT_SIZE, .kind = SMLM_TRACE_KIND_INIT };

	*cfg = (smlm_config_t){ .apps = 0 };
	CONFIG_FIELD(&rec, cfg, period, PERIOD);
	CONFIG_FIELD(&rec, cfg, fast_bytes, FAST_BYTES);
	CONFIG_FIELD(&rec, cfg, normal_bytes, NORMAL_BYTES);
	CONFIG_FIELD(&rec, cfg, dma_bytes, DMA_BYTES);
	CONFIG_FIELD(&rec, cfg, apps, APPS);
	CONFIG_FIELD(&rec, cfg, queues, QUEUES);
	CONFIG_FIELD(&rec, cfg, queue_records, QUEUE_RECORDS);
	CONFIG_FIELD(&rec, cfg, service_cap, SERVICE_CAP);
	CONFIG_FIELD(&rec, cfg, options, OPTIONS);
	*tick_hz = (uint32_t)smlm_trace_field(&rec,
	    SMLM_TRACE_INIT_TICK_HZ_OFFSET, SMLM_TRACE_INIT_TICK_HZ_SIZE);
	*classes = (uint32_t)smlm_trace_field(&rec,
	    SMLM_TRACE_INIT_ARENA_CLASSES_OFFSET,
	    SMLM_TRACE_INIT_ARENA_CLASSES_SIZE);
}
#undef CONFIG_FIELD

/* Every member of smlm_config_t is read back by config_of(). */
#define	CONFIG(m)	sizeof(((smlm_config_t *)0)->m)
static_assert(sizeof(smlm_config_t) == CONFIG(period) + CONFIG(fast_bytes) +
    CONFIG(normal_bytes) + CONFIG(dma_bytes) + CONFIG(apps) + CONFIG(queues) +
    CONFIG(queue_records) + CONFIG(service_cap) + CONFIG(options),
    "config_of() reads every member of smlm_config_t");
#undef CONFIG

bool
schedule_arena_bytes(const smlm_config_t *cfg, uint32_t classes,
    size_t bytes[3])
{
	const size_t fast = smlm_required(cfg, SMLM_MEMORY_FAST);
	const size_t dma = smlm_required(cfg, SMLM_MEMORY_DMA);
	size_t normal = smlm_required(cfg, SMLM_MEMORY_NORMAL);

	bytes[0] = bytes[1] = bytes[2] = 0;
	if (normal == SIZE_MAX || fast == SIZE_MAX || dma == SIZE_MAX)
		return (false);
	if ((classes & (1u << SMLM_MEMORY_FAST)) != 0)
		bytes[SMLM_MEMORY_FAST - 1] = fast;
	else if (ckd_add(&normal, normal, fast))
		return (false);
	if ((classes & (1u << SMLM_MEMORY_NORMAL)) != 0)
		bytes[SMLM_MEMORY_NORMAL - 1] = normal;
	if ((classes & (1u << SMLM_MEMORY_DMA)) != 0)
		bytes[SMLM_MEMORY_DMA - 1] = dma;
	return (true);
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
	size_t bytes[3];
	uint64_t sum;

	(void)ctx;
	config_of(init, &cfg, &tick_hz, &classes);
	if (!schedule_arena_bytes(&cfg, classes, bytes) ||
	    ckd_add(&sum, (uint64_t)bytes[0], (uint64_t)bytes[1]) ||
	    ckd_add(&sum, sum, (uint64_t)bytes[2]))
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
		config_of(rec->payload, &s->config, &s->tick_hz,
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
	case SMLM_TRACE_KIND_OVERFLOW:
	default:
		/* The reader hands a schedule's input records alone. */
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

/*
 * Whether the record the reader refused as of no known kind is a load:
 * load is a kind of spec/trace, but its layout is open until gate G8a, so
 * every reader refuses it as unknown_kind (tracker
 * trace_open_layout_refusal).  smlm says such a schedule is unsupported,
 * not malformed.  In the binary form the refused record starts at offset,
 * past the records accepted; in the text form it is line sequence (from
 * zero), whose first word is the kind's name.  Reads only within size.
 */
static bool
is_load(const uint8_t *bytes, size_t size, schedule_form_t form,
    size_t offset, uint32_t sequence)
{
#define	NAME(member, name)	member == SMLM_TRACE_KIND_LOAD ? #name :
	const char *const name = SMLM_TRACE_KIND_LIST(NAME) "";
#undef NAME
	const size_t n = strlen(name);
	size_t at = 0;

	if (form == SCHEDULE_BINARY)
		return (offset < size &&
		    size - offset > SMLM_TRACE_HEADER_KIND_OFFSET &&
		    bytes[offset + SMLM_TRACE_HEADER_KIND_OFFSET] ==
		    SMLM_TRACE_KIND_LOAD);
	for (uint32_t line = 0; line < sequence; line++) {
		const uint8_t *nl = memchr(bytes + at, '\n', size - at);

		if (nl == NULL)
			return (false);
		at = (size_t)(nl - bytes) + 1;
	}
	return (size - at >= n && memcmp(bytes + at, name, n) == 0 &&
	    (size - at == n || bytes[at + n] == ' ' || bytes[at + n] == '\n'));
}

/* Reads the whole schedule once, taking each record into w's plan. */
static schedule_verdict_t
walk(readers_t *r, const uint8_t *bytes, size_t size, schedule_form_t form,
    const schedule_limits_t *limits, walk_t *w)
{
	const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t),
		.required = required,
	};
	smlm_trace_reader_t *reader;
	smlm_trace_record_t rec;
	smlm_trace_status_t status;
	schedule_verdict_t v = { .kind = SCHEDULE_READ };

	if (form == SCHEDULE_TEXT) {
		smlm_trace_text_reader_init(&r->text, SMLM_TRACE_MODE_SCHEDULE,
		    bytes, size, &limits->trace, limits->line, &engine);
		reader = &r->text.reader;
	} else {
		smlm_trace_reader_init(&r->binary, SMLM_TRACE_MODE_SCHEDULE,
		    bytes, size, &limits->trace, &engine);
		reader = &r->binary;
	}
	for (;;) {
		status = form == SCHEDULE_TEXT ?
		    smlm_trace_text_next(&r->text, &rec) :
		    smlm_trace_next(&r->binary, &rec);
		if (status != SMLM_TRACE_STATUS_RECORD)
			break;
		v = take(w, &rec);
		if (v.kind != SCHEDULE_READ)
			return (v);
		if (form == SCHEDULE_BINARY)
			w->offset += SMLM_TRACE_HEADER_SIZE +
			    (size_t)rec.length;
	}
	if (status == SMLM_TRACE_STATUS_REFUSED) {
		v.kind = SCHEDULE_REFUSED;
		v.rule = smlm_trace_refusal(reader, &v.sequence);
		if (v.rule == SMLM_TRACE_REFUSAL_RULE_UNKNOWN_KIND &&
		    is_load(bytes, size, form, w->offset, v.sequence)) {
			v.kind = SCHEDULE_APPS;
			v.record = SMLM_TRACE_KIND_LOAD;
		}
	} else if (w->s->calls != NULL && w->calls > 0) {
		w->s->calls[w->calls - 1].intakes = w->intakes;
	}
	return (v);
}

schedule_verdict_t
schedule_read(const uint8_t *bytes, size_t size,
    const schedule_limits_t *limits, schedule_t *out)
{
	const schedule_form_t form = size > 0 &&
	    bytes[0] == SMLM_TRACE_KIND_INIT ? SCHEDULE_BINARY : SCHEDULE_TEXT;
	schedule_t s = { .calls = NULL };
	walk_t w = { .s = &s };
	schedule_verdict_t v;
	readers_t *r = malloc(sizeof(*r));

	*out = (schedule_t){ .calls = NULL };
	if (r == NULL)
		return ((schedule_verdict_t){ .kind = SCHEDULE_NO_MEMORY });
	v = walk(r, bytes, size, form, limits, &w);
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
	v = walk(r, bytes, size, form, limits, &w);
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

const char *
schedule_rule_name(smlm_trace_refusal_rule_t rule)
{
#define	NAME(member, name)	case member: return (#name);
	switch (rule) {
	SMLM_TRACE_REFUSAL_RULE_LIST(NAME)
	default:
		return (NULL);
	}
#undef NAME
}
