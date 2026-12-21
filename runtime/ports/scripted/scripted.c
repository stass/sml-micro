/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scripted logical-time mode of the bare-metal ports (scripted.h),
 * which reaches its port only through the five calls scripted.h names.
 *
 * A schedule is untrusted input even when the firmware links it in.  The
 * mode reads it twice with the runtime's readers (trace_reader.h), which
 * check every record before handing it out: the first reading checks it
 * whole and runs nothing, so a schedule refused at its last record runs
 * nothing; the second, over the same bytes, hands its records out one at a
 * time as the replay needs them.  The reader holds the next record, and
 * each part of the replay takes it only when it is the kind that part
 * expects:
 *
 *  - the host calls (start, run) are taken between calls;
 *  - an observation (port.now) takes an observe and the admit and record
 *    records that follow it, posting each record through smlm_post_isr();
 *  - a poll (port.poll) takes a stop when the run has spent the fuel the
 *    stop names.
 *
 * Any other record where one part expects its own is a departure: the run
 * is stopped, nothing more is taken, and the mode reports the record's
 * sequence number.  A post that the ring refuses makes the schedule
 * malformed, reported by the sequence number of its admit, as smlm does.
 *
 * The mode's state is one static object: the reader of the text form holds
 * a record of up to 64 KiB, too large for the stack, and a port may hold
 * statics.  Everything the mode says is its own text, numbers and generated
 * rule names, and what it writes besides is the engine's trace, so no byte
 * of the schedule reaches the console.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "scripted.h"
#include "smlm_image.h"
#include "smlm_trace.h"
#include "smlmicro.h"
#include "trace_reader.h"

/*
 * The reader's limits, the mode's bounds on a schedule: its records, a line of
 * the text form, and the
 * total fuel of its runs, which bounds the work it makes the core do, and
 * the number of its load calls, whose work costs no fuel.  Its
 * bytes are the firmware's own; the memory is what the port's link
 * places (required()).
 */
#define	LIMIT_RECORDS	((uint64_t)1 << 20)
#define	LIMIT_LINE	((uint64_t)4096)
#define	LIMIT_FUEL	((uint64_t)1 << 32)
#define	LIMIT_LOADS	((uint64_t)64)

/* The memory classes an arena can be of, FAST to DMA. */
#define	CLASSES		((size_t)SMLM_MEMORY_DMA)

/* No departure so far, or what the departure was. */
typedef enum departure {
	FOLLOWING = 0,
	DIVERGED,	/* a record the run did not take in turn */
	REFUSED,	/* a ring refused a post: the schedule is malformed */
} departure_t;

typedef struct script {
	smlm_trace_either_t	 reader;
	smlm_trace_record_t	 rec;		/* the next record, when RECORD */
	smlm_trace_status_t	 status;
	uint32_t		 end;		/* sequence number past the last */
	smlm_engine_t		*engine;	/* once smlm_init() has returned */
	uint64_t		 reading;	/* the clock's last reading */
	uint32_t		 admit;		/* sequence number of the admit */
	departure_t		 departure;
	uint32_t		 at;		/* sequence number it names */
} script_t;

static script_t script;

/* A record's event starts where its fixed fields end (script_now). */
static_assert(SMLM_TRACE_RECORD_EVENT_OFFSET == SMLM_TRACE_RECORD_SIZE,
    "the event follows the record's fixed fields");

/*
 * A line of the mode's text being built, at most this many bytes with its
 * terminator; its longest, a refusal by the longest rule name, is shorter,
 * and a byte past the bound would be dropped, never written over.
 */
#define	SAY_BYTES	((size_t)160)

typedef struct say {
	char	text[SAY_BYTES];
	size_t	length;
} say_t;

/* Counted here: a freestanding port's C library need not give strlen. */
static void
say_text(say_t *line, const char *text)
{
	for (; *text != '\0'; text++)
		if (line->length < SAY_BYTES - 1)
			line->text[line->length++] = *text;
}

static void
say_decimal(say_t *line, uint64_t value)
{
	char digits[20];
	size_t n = 0;

	do {
		digits[n++] = (char)('0' + value % 10);
		value /= 10;
	} while (value != 0);
	while (n > 0 && line->length < SAY_BYTES - 1)
		line->text[line->length++] = digits[--n];
}

/* A line "schedule: <text>". */
static say_t
say_open(const char *text)
{
	say_t line = { .length = 0 };

	say_text(&line, "schedule: ");
	say_text(&line, text);
	return line;
}

static void
say_close(say_t *line)
{
	line->text[line->length] = '\0';
	smlm_scripted_say(line->text);
}

static void
say(const char *text)
{
	say_t line = say_open(text);

	say_close(&line);
}

/* "schedule: <what> at record <sequence><rest>". */
static void
say_at(const char *what, uint32_t sequence, const char *rest)
{
	say_t line = say_open(what);

	say_text(&line, " at record ");
	say_decimal(&line, sequence);
	say_text(&line, rest);
	say_close(&line);
}

/*
 * The arenas of the classes init names (bit c for class code c), sized for
 * cfg and based in the arenas the port places, each asked for once; their
 * count in *count.
 * False when the engine refuses cfg or the set, or a class has no placed
 * arena or needs more than it holds.
 */
static bool
arenas_of(const smlm_config_t *cfg, uint32_t classes,
    smlm_arena_t arenas[CLASSES], size_t *count)
{
	size_t placed[CLASSES];
	uint32_t known = 0;

	*count = 0;
	for (smlm_memory_class c = SMLM_MEMORY_FAST; c <= SMLM_MEMORY_DMA; c++) {
		smlm_arena_t place;

		known |= 1u << c;
		if ((classes & (1u << c)) == 0)
			continue;
		place = smlm_scripted_arena(c);
		if (place.bytes == 0)
			return false;
		placed[*count] = place.bytes;
		arenas[(*count)++] = (smlm_arena_t){ .base = place.base,
		    .memory_class = c };
	}
	if ((classes & ~known) != 0)
		return false;
	if (smlm_size_arenas(arenas, *count, cfg) != SMLM_OK)
		return false;
	for (size_t i = 0; i < *count; i++)
		if (arenas[i].bytes > placed[i])
			return false;
	return true;
}

/*
 * The reader's measure of init against the memory limit: the arenas init
 * needs, together, or UINT64_MAX when the placed arenas cannot hold them,
 * so the reader refuses the schedule before anything runs.
 */
static uint64_t
required(void *ctx, const uint8_t *init)
{
	smlm_config_t cfg;
	smlm_arena_t arenas[CLASSES];
	uint32_t tick_hz, classes;
	size_t count;
	uint64_t sum = 0;

	(void)ctx;
	smlm_trace_init_config(init, &cfg, &tick_hz, &classes);
	if (!arenas_of(&cfg, classes, arenas, &count))
		return UINT64_MAX;
	for (size_t i = 0; i < count; i++)
		sum += arenas[i].bytes;		/* at most CLASSES, each below 4 GiB */
	return sum;
}

/* Starts a reading of the schedule. */
static void
open_reading(script_t *s, const uint8_t *bytes, size_t size)
{
	static const smlm_trace_engine_t engine = {
		.cost_profile = SMLM_IMAGE_COST_PROFILE,
		.event_bytes = sizeof(smlm_event_t),
		.required = required,
	};
	uint64_t memory = 0;
	smlm_trace_limits_t limits;

	for (smlm_memory_class c = SMLM_MEMORY_FAST; c <= SMLM_MEMORY_DMA; c++)
		memory += smlm_scripted_arena(c).bytes;
	limits = (smlm_trace_limits_t){
		.bytes = size,
		.records = LIMIT_RECORDS,
		.memory = memory,
		.fuel = LIMIT_FUEL,
		.loads = LIMIT_LOADS,
	};

	smlm_trace_either_init(&s->reader, SMLM_TRACE_MODE_SCHEDULE, bytes,
	    size, &limits, LIMIT_LINE, &engine);
	s->end = 0;
}

/* Reads the next record into s->rec, or the end of the reading. */
static void
advance(script_t *s)
{
	s->status = smlm_trace_either_next(&s->reader, &s->rec);
	if (s->status == SMLM_TRACE_STATUS_RECORD)
		s->end = s->rec.sequence + 1;
}

/* Whether the next record is one of kind. */
static bool
next_is(const script_t *s, smlm_trace_kind_t kind)
{
	return s->status == SMLM_TRACE_STATUS_RECORD && s->rec.kind == kind;
}

/* The sequence number of the next record, or the one past the last. */
static uint32_t
next_sequence(const script_t *s)
{
	return s->status == SMLM_TRACE_STATUS_RECORD ? s->rec.sequence :
	    s->end;
}

/*
 * The run departed from its schedule at the record numbered at: stop it,
 * keep the clock where it was, and take nothing more.
 */
static void
depart(script_t *s, departure_t departure, uint32_t at)
{
	s->departure = departure;
	s->at = at;
	if (s->engine != NULL)
		smlm_request_stop(s->engine);
}

/*
 * An observation takes the next record, which must be an observe, and
 * posts the records of the admissions that follow it, in order.
 */
static uint64_t
script_now(void *ctx)
{
	script_t *s = ctx;
	smlm_event_t event;
	uint32_t queue;

	if (s->departure != FOLLOWING)
		return s->reading;
	if (!next_is(s, SMLM_TRACE_KIND_OBSERVE)) {
		depart(s, DIVERGED, next_sequence(s));
		return s->reading;
	}
	s->reading = smlm_trace_field(&s->rec, SMLM_TRACE_OBSERVE_CLOCK_OFFSET,
	    SMLM_TRACE_OBSERVE_CLOCK_SIZE);
	advance(s);
	while (s->engine != NULL && (next_is(s, SMLM_TRACE_KIND_ADMIT) ||
	    next_is(s, SMLM_TRACE_KIND_RECORD))) {
		if (s->rec.kind == SMLM_TRACE_KIND_ADMIT) {
			s->admit = s->rec.sequence;
			advance(s);
			continue;
		}
		queue = (uint32_t)smlm_trace_field(&s->rec,
		    SMLM_TRACE_RECORD_QUEUE_OFFSET,
		    SMLM_TRACE_RECORD_QUEUE_SIZE);
		/*
		 * The reader checked that the record carries exactly init's
		 * event_bytes, which is sizeof(smlm_event_t), after its fixed
		 * fields, where the event starts (asserted above).
		 */
		__builtin_memcpy(&event,
		    s->rec.payload + SMLM_TRACE_RECORD_EVENT_OFFSET,
		    sizeof(event));
		if (!smlm_post_isr(s->engine, queue, &event)) {
			depart(s, REFUSED, s->admit);
			break;
		}
		advance(s);
	}
	return s->reading;
}

/* No alarm of a schedule fires; a stop comes from the schedule. */
static void
script_alarm(void *ctx, uint64_t at)
{
	(void)ctx;
	(void)at;
}

/*
 * A stop is the schedule's when the run has spent exactly the fuel it
 * names.  A stop the run passes stays next, in the way of the next
 * observation.
 */
static void
script_poll(void *ctx, uint32_t spent)
{
	script_t *s = ctx;

	if (s->departure != FOLLOWING || !next_is(s, SMLM_TRACE_KIND_STOP))
		return;
	if (smlm_trace_field(&s->rec, SMLM_TRACE_STOP_SPENT_OFFSET,
	    SMLM_TRACE_STOP_SPENT_SIZE) == spent) {
		advance(s);
		smlm_request_stop(s->engine);
	}
}

/* The trace sink: each record to the port's console as it is written. */
static bool
script_trace(void *ctx, const void *bytes, size_t count)
{
	(void)ctx;
	return smlm_scripted_record(bytes, count);
}

/*
 * The first reading: the schedule checked whole.  True when the reader
 * found it complete and no record of it loads an image or stops an app;
 * otherwise reports why, by the record's sequence number.
 */
static bool
check(script_t *s, const uint8_t *bytes, size_t size)
{
	const char *rule;
	uint32_t sequence;
	say_t line;

	open_reading(s, bytes, size);
	for (advance(s); s->status == SMLM_TRACE_STATUS_RECORD; advance(s)) {
		if (s->rec.kind == SMLM_TRACE_KIND_LOAD) {
			say_at("refused", s->rec.sequence, ": it loads an "
			    "image, which this build does not run "
			    "(unsupported)");
			return false;
		}
		if (s->rec.kind == SMLM_TRACE_KIND_STOP_APP) {
			say_at("refused", s->rec.sequence, ": it stops an app, "
			    "which this build does not run (unsupported)");
			return false;
		}
	}
	if (s->status == SMLM_TRACE_STATUS_COMPLETE)
		return true;
	if (s->status != SMLM_TRACE_STATUS_REFUSED) {
		say("refused: the reading did not complete");
		return false;
	}
	rule = smlm_trace_refusal_name(smlm_trace_refusal(
	    smlm_trace_either_reader(&s->reader), &sequence));
	line = say_open("refused at record ");
	say_decimal(&line, sequence);
	say_text(&line, ": ");
	say_text(&line, rule != NULL ? rule : "a rule with no name");
	say_close(&line);
	return false;
}

/*
 * The second reading: the engine of init's configuration on the mode's
 * port, then the schedule's host calls in order.  After each call the next
 * record must be a call or the end: an intake left there is one the run
 * did not take.
 */
static int
follow(script_t *s, const uint8_t *bytes, size_t size)
{
	smlm_port_t port = {
		.ctx = s,
		.now = script_now,
		.alarm = script_alarm,
		.trace = script_trace,
		.poll = script_poll,
	};
	smlm_config_t cfg;
	smlm_arena_t arenas[CLASSES];
	uint32_t classes;
	size_t count;
	smlm_engine_t *engine;
	smlm_err err;
	uint32_t fuel;
	uint64_t deadline;

	open_reading(s, bytes, size);
	advance(s);
	/* The first reading accepted these bytes: init comes first. */
	if (!next_is(s, SMLM_TRACE_KIND_INIT)) {
		say("refused: the second reading differs (a bug)");
		return SMLM_SCRIPTED_REFUSED;
	}
	smlm_trace_init_config(s->rec.payload, &cfg, &port.tick_hz, &classes);
	if (!arenas_of(&cfg, classes, arenas, &count)) {
		say("refused: the configuration needs arenas this port does "
		    "not place");
		return SMLM_SCRIPTED_REFUSED;
	}
	advance(s);
	err = smlm_scripted_init(&engine, arenas, count, &cfg, &port);
	if (err == SMLM_ERR_PORT) {
		say("the port is not quiet or already serves an engine");
		return SMLM_SCRIPTED_REFUSED;
	}
	if (err != SMLM_OK) {
		/* The replay stops at a refused init. */
		say_t line = say_open("the engine refused the schedule's "
		    "configuration (error ");

		say_decimal(&line, err);
		say_text(&line, ")");
		say_close(&line);
		return SMLM_SCRIPTED_REFUSED;
	}
	s->engine = engine;

	while (s->departure == FOLLOWING &&
	    s->status == SMLM_TRACE_STATUS_RECORD) {
		if (s->rec.kind == SMLM_TRACE_KIND_START) {
			advance(s);
			/* Its result is in the trace; a schedule has none. */
			(void)smlm_start(engine);
		} else if (s->rec.kind == SMLM_TRACE_KIND_RUN) {
			fuel = (uint32_t)smlm_trace_field(&s->rec,
			    SMLM_TRACE_RUN_FUEL_OFFSET,
			    SMLM_TRACE_RUN_FUEL_SIZE);
			deadline = smlm_trace_field(&s->rec,
			    SMLM_TRACE_RUN_DEADLINE_OFFSET,
			    SMLM_TRACE_RUN_DEADLINE_SIZE);
			advance(s);
			(void)smlm_run(engine, fuel, deadline);
		} else {
			/* An intake the call before did not take. */
			depart(s, DIVERGED, s->rec.sequence);
		}
	}
	smlm_scripted_quiesce();
	s->engine = NULL;

	switch (s->departure) {
	case FOLLOWING:
		break;
	case REFUSED:
		say_at("refused", s->at, ": the ring has no room for the "
		    "admission (malformed)");
		return SMLM_SCRIPTED_REFUSED;
	case DIVERGED:
		say_at("the run departed from the schedule", s->at, "");
		return SMLM_SCRIPTED_DIVERGED;
	}
	if (s->status != SMLM_TRACE_STATUS_COMPLETE) {
		say("refused: the second reading differs (a bug)");
		return SMLM_SCRIPTED_REFUSED;
	}
	say("followed");
	return SMLM_SCRIPTED_FOLLOWED;
}

int
smlm_scripted(const uint8_t *schedule, size_t size)
{
	/* In place: a compound literal of its size would be on the stack. */
	__builtin_memset(&script, 0, sizeof(script));
	script.departure = FOLLOWING;
	if (!check(&script, schedule, size))
		return SMLM_SCRIPTED_REFUSED;
	return follow(&script, schedule, size);
}
