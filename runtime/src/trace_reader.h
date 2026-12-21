/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of a replay trace or a schedule in its binary form or in
 * smlm's text form (the format, the
 * text form, the grammar and the order of the checks are spec/trace's, its
 * tables generated into smlm_trace.h).  The text reader reads each line as
 * the record it is the text of (trace_text.h) and checks that record as
 * the binary reader checks one; what follows holds for both.
 *
 * A trace is untrusted input.  The reader walks bytes the caller holds,
 * one record at a time: smlm_trace_next() checks the next record against
 * every rule of spec/trace in the rank order of smlm_trace_refusal_rule_t
 * and hands it on only when it breaks none, so a caller never sees a
 * record the grammar does not allow where it stands.  At the end it gives
 * the reading: complete, partial (the trace ended with overflow) or
 * refused, with the sequence number and the first rule of the first
 * record that broke one.  Every length, count and sum is checked against
 * the bytes present and the caller's limits before anything is read or
 * counted for it, and no byte past a record's length is read.
 *
 * The reader reads only through its own fields and the bytes it was
 * given, which the caller must not change while it reads (the reader
 * decodes each field once per decision, but a record it handed on points
 * into those bytes).  It allocates nothing, calls nothing but the
 * caller's required function, and has no static state.
 */

#ifndef SMLM_TRACE_READER_H
#define SMLM_TRACE_READER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_trace.h"

/* smlmicro.h's; named here so a reader's consumer needs no more of it. */
struct smlm_config;

/* What the bytes are: a trace, or a schedule, its input records alone. */
typedef enum smlm_trace_mode {
	SMLM_TRACE_MODE_TRACE = 1,
	SMLM_TRACE_MODE_SCHEDULE,
} smlm_trace_mode_t;

/*
 * The reader's limits, which the reading tool sets and the trace never
 * does: the bytes of the trace, its records, the memory init's
 * configuration requires, the total fuel of its run records, and the
 * number of its load records, whose work costs no fuel.
 */
typedef struct smlm_trace_limits smlm_trace_limits_t;

struct smlm_trace_limits {
	uint64_t	bytes;
	uint64_t	records;
	uint64_t	memory;
	uint64_t	fuel;
	uint64_t	loads;
};

/*
 * The memory the configuration of an init record requires on this host,
 * as smlm_required gives it.  init is the record's payload, whole
 * (SMLM_TRACE_INIT_SIZE bytes), its fields at the offsets smlm_trace.h
 * gives.  A configuration the function cannot size gives UINT64_MAX, which
 * every memory limit refuses.  The function is required: the reader calls
 * it on every init it reads.
 */
typedef uint64_t smlm_trace_required_fn(void *ctx, const uint8_t *init);

/* What the replaying engine has, which init's fields must match. */
typedef struct smlm_trace_engine smlm_trace_engine_t;

struct smlm_trace_engine {
	uint32_t		 cost_profile;
	uint32_t		 event_bytes;
	smlm_trace_required_fn	*required;
	void			*ctx;
};

/* What smlm_trace_next() and smlm_trace_text_next() give. */
typedef enum smlm_trace_status {
	/* *out holds the next record, checked. */
	SMLM_TRACE_STATUS_RECORD = 1,
	/*
	 * The reading ended between calls, after an init that failed, or in
	 * a schedule after a run.
	 */
	SMLM_TRACE_STATUS_COMPLETE,
	/* The reading ended with overflow. */
	SMLM_TRACE_STATUS_PARTIAL,
	/* The bytes break a rule: smlm_trace_refusal() names it. */
	SMLM_TRACE_STATUS_REFUSED,
} smlm_trace_status_t;

/*
 * A checked record: its header's fields, its position from zero, and its
 * payload, length bytes in the caller's bytes.  Every field of its kind's
 * layout lies within the payload, and a record of a kind that carries
 * bytes carries exactly init's event_bytes.
 */
typedef struct smlm_trace_record smlm_trace_record_t;

struct smlm_trace_record {
	uint64_t	 index;
	uint64_t	 fuel;
	const uint8_t	*payload;
	uint32_t	 sequence;
	uint16_t	 length;
	smlm_trace_kind_t kind;
};

/*
 * Where the grammar stands before the next record (spec/trace, `context`):
 * the reader's own state, named here so its storage can be the caller's.
 */
typedef enum smlm_trace_ctx {
	SMLM_TRACE_CTX_START = 1,
	SMLM_TRACE_CTX_TOP,
	SMLM_TRACE_CTX_INIT,
	SMLM_TRACE_CTX_CALL,
	SMLM_TRACE_CTX_FAILED,
	SMLM_TRACE_CTX_ENTRY,
	SMLM_TRACE_CTX_RUN,
	SMLM_TRACE_CTX_FRESH,
	SMLM_TRACE_CTX_OBS,
	SMLM_TRACE_CTX_ADMIT,
	SMLM_TRACE_CTX_STOPPED,
	SMLM_TRACE_CTX_ENTRIES,
	SMLM_TRACE_CTX_REREAD,
	SMLM_TRACE_CTX_ITEMS,
	SMLM_TRACE_CTX_STORED,
	SMLM_TRACE_CTX_ENDED,
} smlm_trace_ctx_t;

/*
 * A reader.  The caller provides its storage and touches no member: only
 * the functions this header declares read or write them.
 */
typedef struct smlm_trace_reader smlm_trace_reader_t;

struct smlm_trace_reader {
	const uint8_t		*bytes;
	size_t			 size;
	size_t			 at;		/* bytes read: records, skipped lines */
	uint64_t		 index;		/* records read */
	uint64_t		 fuel;		/* total fuel of their runs */
	uint64_t		 loads;		/* their load records */
	smlm_trace_limits_t	 limits;
	smlm_trace_engine_t	 engine;
	smlm_trace_mode_t	 mode;
	smlm_trace_status_t	 status;	/* RECORD until the end */
	smlm_trace_refusal_rule_t rule;		/* when REFUSED */
	uint32_t		 refused_at;	/* its sequence number */
	/*
	 * The grammar's state (spec/trace, `at`).  Inside a load, remain is
	 * the entries or storage observations still owed and low the place
	 * of the next list element among the current entry's.
	 */
	smlm_trace_ctx_t	 ctx;
	uint32_t		 remain;
	uint32_t		 queue;
	uint64_t		 low;
	/*
	 * What the grammar of a load reads besides: the entries of the last
	 * load that reads any, the list counts of the entry being read, and
	 * whether a start, a load, an open load call of a trace and a load
	 * that succeeded were read.
	 */
	uint32_t		 entries;
	uint32_t		 lists[SMLM_TRACE_POLICY_LIST_NAME_COUNT];
	bool			 started;
	bool			 loaded;
	bool			 in_load;
	bool			 load_ok;
	/* init's fields the rules read, once init is accepted. */
	uint32_t		 apps;
	uint32_t		 queues;
	uint32_t		 queue_records;
	uint32_t		 event_bytes;
};

/* Starts reading the size bytes at bytes as a trace or a schedule. */
void	smlm_trace_reader_init(smlm_trace_reader_t *r, smlm_trace_mode_t mode,
	    const uint8_t *bytes, size_t size, const smlm_trace_limits_t *limits,
	    const smlm_trace_engine_t *engine);

/*
 * Checks the next record.  Gives SMLM_TRACE_STATUS_RECORD with *out filled
 * when it breaks no rule; otherwise the reading's end, which every later
 * call gives again, leaving *out unchanged.
 */
smlm_trace_status_t smlm_trace_next(smlm_trace_reader_t *r,
	    smlm_trace_record_t *out);

/*
 * The rule a refused reading broke and, in *sequence, the sequence number
 * of the record that broke it (at the end, the number the next record
 * would have had).  Only after SMLM_TRACE_STATUS_REFUSED.
 */
smlm_trace_refusal_rule_t smlm_trace_refusal(const smlm_trace_reader_t *r,
	    uint32_t *sequence);

/*
 * The offset in the bytes up to which r has read: after a record, the end
 * of the record or of its line; after a refusal, where the record or line
 * it refused starts, past the comment and empty lines before it, or at
 * the end of the bytes, where their trailing bytes start.
 */
size_t	smlm_trace_offset(const smlm_trace_reader_t *r);

/* The most bytes a record has in the binary form: its length is a u16. */
#define	SMLM_TRACE_RECORD_BYTES_MAX	(SMLM_TRACE_HEADER_SIZE + UINT16_MAX)

/*
 * A reader of the text form (spec/trace; trace_text.h): the binary
 * reader's state and checks, with the limit on the bytes of a line before
 * its newline and the record the last line read is the text of, in the
 * binary form.  The caller provides its storage and touches no member.
 */
typedef struct smlm_trace_text_reader smlm_trace_text_reader_t;

struct smlm_trace_text_reader {
	smlm_trace_reader_t	 reader;
	uint64_t		 line_max;
	uint8_t			 record[SMLM_TRACE_RECORD_BYTES_MAX];
};

/*
 * Starts reading the size bytes at bytes, in the text form, as a trace or
 * a schedule; limits.bytes counts the text's bytes, and line bounds the
 * bytes of each line before its newline.
 */
void	smlm_trace_text_reader_init(smlm_trace_text_reader_t *t,
	    smlm_trace_mode_t mode, const uint8_t *bytes, size_t size,
	    const smlm_trace_limits_t *limits, uint64_t line,
	    const smlm_trace_engine_t *engine);

/*
 * Reads the next line as the record it is the text of and checks that
 * record as smlm_trace_next() checks a binary one, after the text form's
 * own two refusals (line_too_long, malformed_line) in their ranks.  *out's
 * payload is t's record, which the next call overwrites.  The refusal is
 * smlm_trace_refusal(&t->reader, ...), naming the line by its record's
 * sequence number, which counts lines of records only: comment lines (the
 * first byte '#') and empty lines are skipped (spec/trace).
 */
smlm_trace_status_t smlm_trace_text_next(smlm_trace_text_reader_t *t,
	    smlm_trace_record_t *out);

/*
 * A reader of either form, which tells them apart by the first byte: the
 * binary form when it is init's kind code (SMLM_TRACE_KIND_INIT), which no
 * line of the text form starts with (a kind's name, a comment's '#', an
 * empty line's newline), and the text form otherwise.  In the binary form
 * text.reader is the reader and the rest of text is unused.  The caller
 * provides its storage, too large for a small stack, and touches no member.
 */
typedef struct smlm_trace_either smlm_trace_either_t;

struct smlm_trace_either {
	smlm_trace_text_reader_t text;
	bool			 binary;
};

/*
 * Starts reading the size bytes at bytes in their form, with the line
 * bound of the text form; then the next record of either form, checked.
 * smlm_trace_either_reader() gives the reader for smlm_trace_refusal() and
 * smlm_trace_offset().
 */
void	smlm_trace_either_init(smlm_trace_either_t *r, smlm_trace_mode_t mode,
	    const uint8_t *bytes, size_t size, const smlm_trace_limits_t *limits,
	    uint64_t line, const smlm_trace_engine_t *engine);
smlm_trace_status_t smlm_trace_either_next(smlm_trace_either_t *r,
	    smlm_trace_record_t *out);
const smlm_trace_reader_t *smlm_trace_either_reader(
	    const smlm_trace_either_t *r);

/* The name spec/trace gives a refusal rule, or NULL for none. */
const char	*smlm_trace_refusal_name(smlm_trace_refusal_rule_t rule);

/*
 * Init's configuration, tick rate and set of arena classes (bit c for class
 * code c), read back from an init payload the reader accepted
 * (SMLM_TRACE_INIT_SIZE bytes), as the writer stored them (trace_writer.c):
 * what a replay makes its engine with.
 */
void	smlm_trace_init_config(const uint8_t *init, struct smlm_config *cfg,
	    uint32_t *tick_hz, uint32_t *classes);

/*
 * The unsigned little-endian field of size bytes (1 to 8) at offset in a
 * checked record's payload, offset and size from smlm_trace.h for its kind;
 * 0 for a field the payload does not hold, so the macros of another kind
 * read nothing past the record.
 */
static inline uint64_t
smlm_trace_field(const smlm_trace_record_t *rec, size_t offset, size_t size)
{
	uint64_t v = 0;

	if (offset > rec->length || size > rec->length - offset)
		return (0);
	for (size_t i = size; i > 0; i--)
		v = (v << 8) | rec->payload[offset + i - 1];
	return (v);
}

#endif /* !SMLM_TRACE_READER_H */
