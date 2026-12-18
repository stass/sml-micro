/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A schedule as smlm runs it in logical time (design section 17,
 * "Replaying"; section 21, "Logical time").
 *
 * schedule_read() takes the bytes of a schedule in the binary or the
 * text form, telling them apart by the first byte, and gives a plan: the
 * configuration and tick rate of its init, the host calls it makes after
 * init in order, and the intakes the POSIX port answers the runs with (smlm_posix_intake_t), each with the sequence
 * number of the record it came from, so a departure the port reports is
 * named by its record.  The runtime's readers (trace_reader.h) check every
 * record before it is used; the plan is built whole, in two readings of
 * the same bytes (one counts, one fills), before anything runs, so a
 * schedule refused at its last record runs nothing.  It is a function of
 * its inputs: it reads nothing but the bytes and allocates the plan alone.
 *
 * A schedule that loads an image is refused as unsupported: the load's
 * payload, which image it takes and the policy it gives, has no layout
 * (tracker trace_reader_and_decoder).  So is one that stops an app: only a
 * load makes one, and smlm_app_id has no definition.
 */

#ifndef SMLM_SCHEDULE_H
#define SMLM_SCHEDULE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_posix.h"
#include "smlmicro.h"
#include "trace_reader.h"

/* The reader's limits: the four of trace_reader.h and, in text, a line's. */
typedef struct schedule_limits {
	smlm_trace_limits_t	trace;
	uint64_t		line;
} schedule_limits_t;

/* A host call of a schedule after its init. */
typedef enum schedule_call_kind {
	SCHEDULE_START = 1,	/* smlm_start() */
	SCHEDULE_RUN,		/* a run of fuel to deadline */
} schedule_call_kind_t;

/*
 * One host call: its arguments, its record's sequence number, and the
 * intakes the schedule gives the engine up to the next call (the count of
 * the plan's intakes taken once this call returns).
 */
typedef struct schedule_call {
	uint64_t		 deadline;
	size_t			 intakes;
	uint32_t		 fuel;
	uint32_t		 sequence;
	schedule_call_kind_t	 kind;
} schedule_call_t;

/*
 * Where an intake came from: its record's sequence number, and for a POST
 * that of the admit it follows, which a ring's refusal names.
 */
typedef struct schedule_origin {
	uint32_t	sequence;
	uint32_t	admit;
} schedule_origin_t;

/*
 * The plan.  The intakes' POST events point into events; the plan owns
 * every array and schedule_free() releases them.
 */
typedef struct schedule {
	smlm_config_t		 config;
	uint32_t		 tick_hz;
	uint32_t		 arena_classes;	/* bit c for class code c */
	uint64_t		 records;	/* sequence number past the last */
	schedule_call_t		*calls;
	size_t			 call_count;
	smlm_posix_intake_t	*intakes;
	schedule_origin_t	*origins;
	size_t			 intake_count;
	smlm_event_t		*events;
	size_t			 event_count;
} schedule_t;

/* What schedule_read() found. */
typedef enum schedule_verdict_kind {
	SCHEDULE_READ = 1,	/* the plan is whole */
	SCHEDULE_REFUSED,	/* the reader refused: rule, sequence */
	SCHEDULE_APPS,		/* a load or stop_app at sequence: unsupported */
	SCHEDULE_NO_MEMORY,	/* the plan could not be allocated */
} schedule_verdict_kind_t;

typedef struct schedule_verdict {
	schedule_verdict_kind_t		kind;
	smlm_trace_refusal_rule_t	rule;
	smlm_trace_kind_t		record;	/* SCHEDULE_APPS: its kind */
	uint32_t			sequence;
} schedule_verdict_t;

/*
 * Reads size bytes at bytes under limits into *out, which holds a plan
 * exactly when the verdict is SCHEDULE_READ; otherwise *out holds nothing
 * to free.  The bytes are in the binary form when the first is init's kind
 * code (SMLM_TRACE_KIND_INIT), which no line of the text form starts with,
 * and in the text form otherwise.
 */
schedule_verdict_t	schedule_read(const uint8_t *bytes, size_t size,
			    const schedule_limits_t *limits, schedule_t *out);

/* Releases a plan schedule_read() gave; a zeroed plan too. */
void	schedule_free(schedule_t *s);

/* The name spec/trace gives a refusal rule, or NULL for none. */
const char	*schedule_rule_name(smlm_trace_refusal_rule_t rule);

/*
 * The bytes of the arena of each memory class (indexed by class code - 1)
 * that an engine of cfg needs on this host, for the classes the set names
 * (bit c for class code c; the others get 0): without a FAST arena the
 * NORMAL arena holds FAST's figure too (design section 14, "Reservation").
 * False when smlm_required() cannot size cfg or a sum overflows.
 */
bool	schedule_arena_bytes(const smlm_config_t *cfg, uint32_t classes,
	    size_t bytes[3]);

#endif /* !SMLM_SCHEDULE_H */
