/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The trace reader (trace_reader.h).  smlm_trace_next() finds the next
 * whole record or the end of the bytes; smlm_trace_text_next() finds the
 * next whole line or the end, and has trace_text.c write the record the
 * line is the text of in the binary form, which decode() then reads as it
 * reads a binary record.  Either way take() has judge() try every rule of
 * spec/trace on the record in rank order, the text form's two among them,
 * and give the first it breaks.  The grammar is step(): the
 * state after a record from the state before it, or none when the grammar
 * allows no such record there (spec/trace, `step`).  Lengths are checked
 * by subtraction from the bytes that remain, and sums against the limits
 * in 64 bits: a record's end is within the bytes, so within a size_t, and
 * the total fuel of the runs, never past its limit, is compared by
 * subtraction from it.
 */

#include "trace_reader.h"

#include "smlmicro.h"
#include "trace_text.h"

static_assert(SMLM_TRACE_HEADER_SIZE == SMLM_TRACE_HEADER_BYTES,
    "the header's derived size is its stated size");
static_assert(SMLM_TRACE_HEADER_KIND_SIZE == 1, "kind is a u8");
static_assert(SMLM_TRACE_HEADER_ZERO_SIZE == 1, "zero is a u8");
static_assert(SMLM_TRACE_HEADER_LENGTH_SIZE == 2, "length is a u16");
static_assert(SMLM_TRACE_HEADER_SEQUENCE_SIZE == 4,
    "the sequence number wraps at 2^32, as uint32_t does");
static_assert(SMLM_TRACE_HEADER_FUEL_SIZE == 8, "fuel is a u64");
/* u32() reads every payload field the rules read. */
static_assert(SMLM_TRACE_INIT_FORMAT_VERSION_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_INIT_COST_PROFILE_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_INIT_EVENT_BYTES_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_INIT_APPS_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_INIT_QUEUES_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_INIT_QUEUE_RECORDS_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_RESULT_CODE_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_RUN_FUEL_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_ADMIT_QUEUE_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_ADMIT_COUNT_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_RECORD_QUEUE_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_ROUND_FIRST_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_INIT_FORMAT_VERSION_OFFSET == 0,
    "every format version has its version first in init");
static_assert(SMLM_TRACE_LOAD_COUNT_SIZE == 8, "a u64");
static_assert(SMLM_TRACE_LOAD_SELECTION_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_ENTRY_CEILINGS_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_POLICY_ITEM_LIST_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_CEILING_FIGURES < 32,
    "a bit of the set of ceilings for each figure, and one past them");

/*
 * An entry's list counts are its last fields, one u32 for each list in the
 * order of the lists' codes, which run from 0: the count of list code is at
 * LIST_COUNT_OFFSET(code).
 */
#define	LIST_COUNT_OFFSET(code)	(SMLM_TRACE_ENTRY_GRANTS_OFFSET + 4 * (code))
static_assert(SMLM_TRACE_POLICY_LIST_NAME_GRANTS == 0, "the first list");
static_assert(SMLM_TRACE_ENTRY_GRANTS_SIZE == 4, "a u32");
static_assert(SMLM_TRACE_ENTRY_SIZE ==
    LIST_COUNT_OFFSET(SMLM_TRACE_POLICY_LIST_NAME_COUNT),
    "the list counts are the last fields of entry, one u32 each");
#define	LIST_CODE(member, name)						\
	static_assert(member < SMLM_TRACE_POLICY_LIST_NAME_COUNT,	\
	    #name "'s code is below the number of lists");
SMLM_TRACE_POLICY_LIST_NAME_LIST(LIST_CODE)
#undef LIST_CODE

/* A grammar state; ok is false when the grammar allows no such record. */
typedef struct step {
	bool			ok;
	smlm_trace_ctx_t	ctx;
	uint32_t		remain;
	uint32_t		queue;
	uint64_t		low;
} step_t;

/*
 * The header and the facts of one whole record that the rules read, and
 * where it ends in the form read: a binary record, or a line of the text
 * form, which may instead be too long to read or the text of no record.
 */
typedef struct candidate {
	smlm_trace_record_t	rec;
	uint8_t			code;
	uint8_t			zero;
	bool			known;		/* a kind spec/trace names */
	bool			too_long;	/* a line past the line limit */
	bool			malformed;	/* a line of no record of its kind */
	smlm_trace_kind_info_t	info;
	size_t			end;		/* the bytes read through it */
} candidate_t;

static uint64_t
le(const uint8_t *p, size_t size)
{
	uint64_t v = 0;

	for (size_t i = size; i > 0; i--)
		v = (v << 8) | p[i - 1];
	return (v);
}

/* A u32 field of a record whose length was checked to hold it. */
static uint32_t
u32(const candidate_t *c, size_t offset)
{
	return ((uint32_t)smlm_trace_field(&c->rec, offset, 4));
}

void
smlm_trace_reader_init(smlm_trace_reader_t *r, smlm_trace_mode_t mode,
    const uint8_t *bytes, size_t size, const smlm_trace_limits_t *limits,
    const smlm_trace_engine_t *engine)
{
	*r = (smlm_trace_reader_t){
		.bytes = bytes,
		.size = size,
		.limits = *limits,
		.engine = *engine,
		.mode = mode,
		.status = SMLM_TRACE_STATUS_RECORD,
		.ctx = SMLM_TRACE_CTX_START,
	};
}

static step_t
to(smlm_trace_ctx_t ctx)
{
	return ((step_t){ .ok = true, .ctx = ctx });
}

static bool
in_run(smlm_trace_ctx_t c)
{
	return (c == SMLM_TRACE_CTX_RUN || c == SMLM_TRACE_CTX_FRESH ||
	    c == SMLM_TRACE_CTX_OBS);
}

static bool
may_return(smlm_trace_ctx_t c)
{
	return (in_run(c) || c == SMLM_TRACE_CTX_STOPPED);
}

/*
 * Where a schedule, which has no result, may leave a load: after what it
 * read, or in a load after another, which the engine may have refused for
 * its state before it read anything.
 */
static bool
load_may_end(smlm_trace_ctx_t c)
{
	return (c == SMLM_TRACE_CTX_REREAD || c == SMLM_TRACE_CTX_STORED);
}

static bool
may_end(smlm_trace_mode_t mode, smlm_trace_ctx_t c)
{
	if (c == SMLM_TRACE_CTX_TOP)
		return (true);
	if (mode == SMLM_TRACE_MODE_TRACE)
		return (c == SMLM_TRACE_CTX_FAILED);
	return (may_return(c) || load_may_end(c));
}

/* Where a host call other than init may start (spec/trace, call_from). */
static bool
call_from(smlm_trace_mode_t mode, smlm_trace_ctx_t c)
{
	return (c == SMLM_TRACE_CTX_TOP ||
	    (mode == SMLM_TRACE_MODE_SCHEDULE &&
	    (may_return(c) || load_may_end(c))));
}

/*
 * A decision other than the closers and the observation's period: inside
 * init, a call or what a load of a trace stored it stays there; inside a
 * run of a trace it leaves any observation.
 */
static step_t
decision(const smlm_trace_reader_t *r)
{
	bool trace = r->mode == SMLM_TRACE_MODE_TRACE;

	if (r->ctx == SMLM_TRACE_CTX_INIT || r->ctx == SMLM_TRACE_CTX_CALL)
		return (to(r->ctx));
	if (r->ctx == SMLM_TRACE_CTX_STORED && trace)
		return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_STORED,
		    .remain = r->remain });
	if (in_run(r->ctx) && trace)
		return (to(SMLM_TRACE_CTX_RUN));
	return ((step_t){ .ok = false });
}

/*
 * The entries c's load reads, or false when it is its record alone: a
 * selection that is not null with a count within init's apps, unless the
 * engine refuses the load for its state (after a start, or in a trace
 * after a load that succeeded).  The count, the host's, is compared at its
 * full width before it is narrowed.
 */
static bool
load_reads(const smlm_trace_reader_t *r, const candidate_t *c, uint32_t *n)
{
	uint64_t count = smlm_trace_field(&c->rec, SMLM_TRACE_LOAD_COUNT_OFFSET,
	    SMLM_TRACE_LOAD_COUNT_SIZE);

	if (r->started || r->load_ok ||
	    u32(c, SMLM_TRACE_LOAD_SELECTION_OFFSET) !=
	    SMLM_TRACE_LOAD_SELECTION_GIVEN || count > r->apps)
		return (false);
	*n = (uint32_t)count;
	return (true);
}

/* The count of list code of c's entry. */
static uint32_t
list_count(const candidate_t *c, uint32_t code)
{
	return (u32(c, LIST_COUNT_OFFSET(code)));
}

/* The counts of c's entry's lists, by code. */
static void
read_lists(const candidate_t *c,
    uint32_t lists[SMLM_TRACE_POLICY_LIST_NAME_COUNT])
{
	for (uint32_t code = 0; code < SMLM_TRACE_POLICY_LIST_NAME_COUNT;
	    code++)
		lists[code] = list_count(c, code);
}

/*
 * Whether c's entry has a list past its bound: the load refuses it and
 * reads no element of any list.
 */
static bool
past_bound(const candidate_t *c)
{
	smlm_trace_policy_list_name_info_t list;

	for (uint32_t code = 0; code < SMLM_TRACE_POLICY_LIST_NAME_COUNT;
	    code++)
		if (smlm_trace_policy_list_name_lookup((uint8_t)code, &list) &&
		    list_count(c, code) > list.most)
			return (true);
	return (false);
}

/*
 * The elements the lists of an entry within its bounds hold: at most
 * SMLM_TRACE_POLICY_LIST_NAME_COUNT bounds of a u16, so no sum overflows.
 */
static uint64_t
items(const uint32_t *lists)
{
	uint64_t n = 0;

	for (uint32_t code = 0; code < SMLM_TRACE_POLICY_LIST_NAME_COUNT;
	    code++)
		n += lists[code];
	return (n);
}

/*
 * The code of the list whose element is at place p (p below items(lists))
 * among an entry's elements, read list by list in the order of their codes.
 * The bound on code only keeps the read inside lists.
 */
static uint32_t
owed_list(const uint32_t *lists, uint64_t p)
{
	uint32_t code = 0;

	while (code + 1 < SMLM_TRACE_POLICY_LIST_NAME_COUNT &&
	    p >= lists[code]) {
		p -= lists[code];
		code++;
	}
	return (code);
}

/*
 * After an entry's last element, or after an entry with none: the next
 * entry, or what the load stored, at most one observation for each entry.
 */
static step_t
entry_done(const smlm_trace_reader_t *r, uint32_t remain)
{
	if (remain > 0)
		return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_ENTRIES,
		    .remain = remain });
	return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_STORED,
	    .remain = r->entries });
}

/*
 * A load: its record alone, which a trace's result closes; what it stored,
 * when it reads no entry; or its entries, read in a schedule's load after
 * another in `reread`, where the next call or the end may follow instead.
 */
static step_t
load(const smlm_trace_reader_t *r, const candidate_t *c)
{
	bool trace = r->mode == SMLM_TRACE_MODE_TRACE;
	uint32_t n;

	if (!load_reads(r, c, &n))
		return (to(trace ? SMLM_TRACE_CTX_CALL : SMLM_TRACE_CTX_TOP));
	if (n == 0)
		return (to(SMLM_TRACE_CTX_STORED));
	return ((step_t){ .ok = true, .remain = n,
	    .ctx = (!trace && r->loaded) ? SMLM_TRACE_CTX_REREAD :
	    SMLM_TRACE_CTX_ENTRIES });
}

/*
 * An entry the load reads: alone when a list is past its bound, and the
 * result follows; otherwise its lists' elements, if it has any.
 */
static step_t
entry(const smlm_trace_reader_t *r, const candidate_t *c)
{
	uint32_t lists[SMLM_TRACE_POLICY_LIST_NAME_COUNT];

	if (past_bound(c))
		return (to(r->mode == SMLM_TRACE_MODE_TRACE ?
		    SMLM_TRACE_CTX_CALL : SMLM_TRACE_CTX_TOP));
	read_lists(c, lists);
	if (items(lists) > 0)
		return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_ITEMS,
		    .remain = r->remain - 1 });
	return (entry_done(r, r->remain - 1));
}

/* An element of the list owed at its place among the entry's elements. */
static step_t
item(const smlm_trace_reader_t *r, const candidate_t *c)
{
	if (u32(c, SMLM_TRACE_POLICY_ITEM_LIST_OFFSET) !=
	    owed_list(r->lists, r->low))
		return ((step_t){ .ok = false });
	if (r->low + 1 < items(r->lists))
		return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_ITEMS,
		    .remain = r->remain, .low = r->low + 1 });
	return (entry_done(r, r->remain));
}

/* The grammar: the state after c's record, from the state before it. */
static step_t
step(const smlm_trace_reader_t *r, const candidate_t *c)
{
	smlm_trace_ctx_t ctx = r->ctx;
	bool trace = r->mode == SMLM_TRACE_MODE_TRACE;
	step_t none = { .ok = false };

	switch (c->rec.kind) {
	case SMLM_TRACE_KIND_INIT:
		if (ctx != SMLM_TRACE_CTX_START)
			return (none);
		return (to(trace ? SMLM_TRACE_CTX_INIT : SMLM_TRACE_CTX_TOP));
	case SMLM_TRACE_KIND_LOAD:
		if (!call_from(r->mode, ctx))
			return (none);
		return (load(r, c));
	case SMLM_TRACE_KIND_ENTRY:
		if (ctx != SMLM_TRACE_CTX_ENTRIES && ctx != SMLM_TRACE_CTX_REREAD)
			return (none);
		return (entry(r, c));
	case SMLM_TRACE_KIND_POLICY_ITEM:
		if (ctx != SMLM_TRACE_CTX_ITEMS)
			return (none);
		return (item(r, c));
	case SMLM_TRACE_KIND_STORAGE:
		if (ctx != SMLM_TRACE_CTX_STORED || r->remain == 0)
			return (none);
		return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_STORED,
		    .remain = r->remain - 1 });
	case SMLM_TRACE_KIND_START:
	case SMLM_TRACE_KIND_STOP_APP:
		if (!call_from(r->mode, ctx))
			return (none);
		return (to(trace ? SMLM_TRACE_CTX_CALL : SMLM_TRACE_CTX_TOP));
	case SMLM_TRACE_KIND_RUN:
		if (!call_from(r->mode, ctx))
			return (none);
		return (to(SMLM_TRACE_CTX_ENTRY));
	case SMLM_TRACE_KIND_RESULT:
		if (ctx == SMLM_TRACE_CTX_CALL ||
		    (ctx == SMLM_TRACE_CTX_STORED && trace))
			return (to(SMLM_TRACE_CTX_TOP));
		if (ctx != SMLM_TRACE_CTX_INIT)
			return (none);
		if (u32(c, SMLM_TRACE_RESULT_CODE_OFFSET) == SMLM_OK)
			return (to(SMLM_TRACE_CTX_TOP));
		return (to(SMLM_TRACE_CTX_FAILED));
	case SMLM_TRACE_KIND_OBSERVE:
		if (!in_run(ctx) && ctx != SMLM_TRACE_CTX_ENTRY)
			return (none);
		return (to(SMLM_TRACE_CTX_FRESH));
	case SMLM_TRACE_KIND_PERIOD:
		if (ctx != SMLM_TRACE_CTX_FRESH || !trace)
			return (none);
		return (to(SMLM_TRACE_CTX_OBS));
	case SMLM_TRACE_KIND_ADMIT: {
		uint32_t q = u32(c, SMLM_TRACE_ADMIT_QUEUE_OFFSET);
		uint32_t n = u32(c, SMLM_TRACE_ADMIT_COUNT_OFFSET);

		if ((ctx != SMLM_TRACE_CTX_FRESH && ctx != SMLM_TRACE_CTX_OBS) ||
		    q < r->low || n == 0)
			return (none);
		return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_ADMIT,
		    .remain = n, .queue = q, .low = (uint64_t)q + 1 });
	}
	case SMLM_TRACE_KIND_RECORD:
		if (ctx != SMLM_TRACE_CTX_ADMIT ||
		    u32(c, SMLM_TRACE_RECORD_QUEUE_OFFSET) != r->queue)
			return (none);
		if (r->remain > 1)
			return ((step_t){ .ok = true,
			    .ctx = SMLM_TRACE_CTX_ADMIT, .remain = r->remain - 1,
			    .queue = r->queue, .low = r->low });
		return ((step_t){ .ok = true, .ctx = SMLM_TRACE_CTX_OBS,
		    .low = r->low });
	case SMLM_TRACE_KIND_STOP:
		if (!in_run(ctx))
			return (none);
		return (to(SMLM_TRACE_CTX_STOPPED));
	case SMLM_TRACE_KIND_RETURN:
		if (!may_return(ctx) || !trace)
			return (none);
		return (to(SMLM_TRACE_CTX_TOP));
	case SMLM_TRACE_KIND_ROUND:
	case SMLM_TRACE_KIND_VERDICT:
	case SMLM_TRACE_KIND_DISPATCH:
	case SMLM_TRACE_KIND_PASS:
	case SMLM_TRACE_KIND_TURN_END:
	case SMLM_TRACE_KIND_TRANCHE:
		return (decision(r));
	/* Only a load leaves an app out, among what it stored. */
	case SMLM_TRACE_KIND_LEFT_OUT:
		if (ctx != SMLM_TRACE_CTX_STORED)
			return (none);
		return (decision(r));
	case SMLM_TRACE_KIND_OVERFLOW:
		if (!trace || ctx == SMLM_TRACE_CTX_ENDED ||
		    ctx == SMLM_TRACE_CTX_START || ctx == SMLM_TRACE_CTX_FAILED)
			return (none);
		return (to(SMLM_TRACE_CTX_ENDED));
	}
	return (none);
}

/*
 * An identifier or a count outside init's configuration (spec/trace,
 * out_of_configuration).  Only past init, whose values are then known, and
 * on a record of its kind's length.
 */
static bool
outside_configuration(const smlm_trace_reader_t *r, const candidate_t *c)
{
	uint32_t n;

	if (c->rec.kind == SMLM_TRACE_KIND_ADMIT) {
		n = u32(c, SMLM_TRACE_ADMIT_COUNT_OFFSET);
		return (u32(c, SMLM_TRACE_ADMIT_QUEUE_OFFSET) >= r->queues ||
		    n < 1 || n > r->queue_records);
	}
	if (c->rec.kind == SMLM_TRACE_KIND_RECORD)
		return (u32(c, SMLM_TRACE_RECORD_QUEUE_OFFSET) >= r->queues);
	if (c->rec.kind == SMLM_TRACE_KIND_ROUND)
		return (u32(c, SMLM_TRACE_ROUND_FIRST_OFFSET) >= r->apps);
	return (false);
}

/*
 * An input whose enumerated field holds a code with no name, or an entry
 * whose set of ceilings has a bit for no figure (spec/trace,
 * input_code_unnamed): no call is made with a value that names nothing.
 * The enumerated fields and the count of their named codes, which run
 * from 0, are the text form's.  Only on a record of its kind's length.
 */
static bool
code_unnamed(const candidate_t *c)
{
	smlm_trace_text_field_t f;

	if (c->info.role != SMLM_TRACE_ROLE_INPUT)
		return (false);
	for (size_t i = 0; smlm_trace_text_field(c->code, i, &f); i++)
		if (!f.header && f.form == SMLM_TRACE_VALUE_FORM_ENUMERATED &&
		    smlm_trace_field(&c->rec, f.offset, f.size) >= f.codes)
			return (true);
	return (c->rec.kind == SMLM_TRACE_KIND_ENTRY &&
	    u32(c, SMLM_TRACE_ENTRY_CEILINGS_OFFSET) >>
	    SMLM_TRACE_CEILING_FIGURES != 0);
}

/*
 * The first rule c's record breaks, by rank, or 0 when it breaks none;
 * *next is then the grammar's state after it.  A rule that reads a field
 * comes after wrong_length, so the record's length holds the field, except
 * unsupported_version, which reads init's version only when the length
 * holds it.
 */
static smlm_trace_refusal_rule_t
judge(const smlm_trace_reader_t *r, const candidate_t *c, step_t *next)
{
	const smlm_trace_record_t *rec = &c->rec;
	bool init = c->known && rec->kind == SMLM_TRACE_KIND_INIT;
	bool past_init = r->ctx != SMLM_TRACE_CTX_START;

	if (rec->index >= r->limits.records)
		return (SMLM_TRACE_REFUSAL_RULE_LIMIT_RECORDS);
	if (c->too_long)
		return (SMLM_TRACE_REFUSAL_RULE_LINE_TOO_LONG);
	if ((uint64_t)c->end > r->limits.bytes)
		return (SMLM_TRACE_REFUSAL_RULE_LIMIT_BYTES);
	/* Counted by the header's kind, before the payload is read. */
	if (c->code == SMLM_TRACE_KIND_LOAD && r->loads >= r->limits.loads)
		return (SMLM_TRACE_REFUSAL_RULE_LIMIT_LOADS);
	if (!c->known)
		return (SMLM_TRACE_REFUSAL_RULE_UNKNOWN_KIND);
	if (c->malformed)
		return (SMLM_TRACE_REFUSAL_RULE_MALFORMED_LINE);
	if (init && rec->length >= SMLM_TRACE_INIT_FORMAT_VERSION_SIZE &&
	    u32(c, SMLM_TRACE_INIT_FORMAT_VERSION_OFFSET) !=
	    SMLM_TRACE_FORMAT_VERSION)
		return (SMLM_TRACE_REFUSAL_RULE_UNSUPPORTED_VERSION);
	if (c->zero != 0)
		return (SMLM_TRACE_REFUSAL_RULE_ZERO_BYTE);
	/* A carrying kind's length is known only from an accepted init. */
	if (!c->info.carries || past_init) {
		uint64_t want = c->info.fixed_bytes;

		if (c->info.carries)
			want += r->event_bytes;
		if (rec->length != want)
			return (SMLM_TRACE_REFUSAL_RULE_WRONG_LENGTH);
	}
	if (code_unnamed(c))
		return (SMLM_TRACE_REFUSAL_RULE_INPUT_CODE_UNNAMED);
	if (rec->sequence != (uint32_t)rec->index)
		return (SMLM_TRACE_REFUSAL_RULE_SEQUENCE_GAP);
	if (r->ctx == SMLM_TRACE_CTX_ENDED)
		return (SMLM_TRACE_REFUSAL_RULE_AFTER_OVERFLOW);
	*next = step(r, c);
	if (!past_init && !next->ok)
		return (SMLM_TRACE_REFUSAL_RULE_MISSING_INIT);
	if (past_init && outside_configuration(r, c))
		return (SMLM_TRACE_REFUSAL_RULE_OUT_OF_CONFIGURATION);
	if (init && u32(c, SMLM_TRACE_INIT_COST_PROFILE_OFFSET) !=
	    r->engine.cost_profile)
		return (SMLM_TRACE_REFUSAL_RULE_UNSUPPORTED_COST_PROFILE);
	if (init && u32(c, SMLM_TRACE_INIT_EVENT_BYTES_OFFSET) !=
	    r->engine.event_bytes)
		return (SMLM_TRACE_REFUSAL_RULE_UNSUPPORTED_EVENT_BYTES);
	if (init && r->engine.required(r->engine.ctx, rec->payload) >
	    r->limits.memory)
		return (SMLM_TRACE_REFUSAL_RULE_LIMIT_MEMORY);
	if (!next->ok && r->ctx != SMLM_TRACE_CTX_ADMIT)
		return (SMLM_TRACE_REFUSAL_RULE_OUT_OF_PLACE);
	if (!next->ok)
		return (SMLM_TRACE_REFUSAL_RULE_ADMIT_SHORT);
	if (rec->kind == SMLM_TRACE_KIND_RUN &&
	    u32(c, SMLM_TRACE_RUN_FUEL_OFFSET) > r->limits.fuel - r->fuel)
		return (SMLM_TRACE_REFUSAL_RULE_LIMIT_FUEL);
	return (0);
}

static smlm_trace_status_t
refuse(smlm_trace_reader_t *r, smlm_trace_refusal_rule_t rule)
{
	r->rule = rule;
	r->refused_at = (uint32_t)r->index;
	r->status = SMLM_TRACE_STATUS_REFUSED;
	return (r->status);
}

/*
 * The end of the bytes, after r->index whole records and trailing bytes
 * that make no whole record: in the text form a last line without its
 * newline, which may be longer than the line limit, after comment and
 * empty lines, of which one may be too long (too_long) and which count
 * toward the limit on bytes.  The binary form's bytes past its last record
 * are all trailing.
 */
static smlm_trace_status_t
finish(smlm_trace_reader_t *r, size_t trailing, bool too_long)
{
	if (too_long)
		return (refuse(r, SMLM_TRACE_REFUSAL_RULE_LINE_TOO_LONG));
	if ((uint64_t)r->size > r->limits.bytes)
		return (refuse(r, SMLM_TRACE_REFUSAL_RULE_LIMIT_BYTES));
	if (trailing > 0)
		return (refuse(r, SMLM_TRACE_REFUSAL_RULE_TRUNCATED));
	if (r->ctx == SMLM_TRACE_CTX_START)
		return (refuse(r, SMLM_TRACE_REFUSAL_RULE_MISSING_INIT));
	if (r->ctx == SMLM_TRACE_CTX_ADMIT)
		return (refuse(r, SMLM_TRACE_REFUSAL_RULE_ADMIT_SHORT));
	if (r->ctx == SMLM_TRACE_CTX_ENDED)
		r->status = SMLM_TRACE_STATUS_PARTIAL;
	else if (may_end(r->mode, r->ctx))
		r->status = SMLM_TRACE_STATUS_COMPLETE;
	else
		return (refuse(r, SMLM_TRACE_REFUSAL_RULE_UNFINISHED_CALL));
	return (r->status);
}

/* Takes init's values the later rules read, from an accepted init. */
static void
take_init(smlm_trace_reader_t *r, const candidate_t *c)
{
	r->apps = u32(c, SMLM_TRACE_INIT_APPS_OFFSET);
	r->queues = u32(c, SMLM_TRACE_INIT_QUEUES_OFFSET);
	r->queue_records = u32(c, SMLM_TRACE_INIT_QUEUE_RECORDS_OFFSET);
	r->event_bytes = u32(c, SMLM_TRACE_INIT_EVENT_BYTES_OFFSET);
}

/*
 * Takes an accepted load: counts it, and keeps the entries it reads for the
 * storage observations it may make.  In a trace the load's call stays open
 * until the result that closes it says whether it succeeded.
 */
static void
take_load(smlm_trace_reader_t *r, const candidate_t *c)
{
	uint32_t n;

	r->loads++;
	if (load_reads(r, c, &n))
		r->entries = n;
	r->loaded = true;
	r->in_load = r->mode == SMLM_TRACE_MODE_TRACE;
}

/*
 * The record whose binary form starts at h, its header whole: the next
 * record of r, whether read from the bytes or written from a line.  The
 * caller checks that its payload is whole before reading past the header.
 */
static candidate_t
decode(const smlm_trace_reader_t *r, const uint8_t *h)
{
	candidate_t c = {
		.rec = {
			.index = r->index,
			.fuel = le(h + SMLM_TRACE_HEADER_FUEL_OFFSET, 8),
			.payload = h + SMLM_TRACE_HEADER_SIZE,
			.sequence = (uint32_t)le(h +
			    SMLM_TRACE_HEADER_SEQUENCE_OFFSET, 4),
			.length = (uint16_t)le(h +
			    SMLM_TRACE_HEADER_LENGTH_OFFSET, 2),
			.kind = (smlm_trace_kind_t)h[SMLM_TRACE_HEADER_KIND_OFFSET],
		},
		.code = h[SMLM_TRACE_HEADER_KIND_OFFSET],
		.zero = h[SMLM_TRACE_HEADER_ZERO_OFFSET],
	};

	c.known = smlm_trace_kind_lookup(c.code, &c.info);
	return (c);
}

/*
 * Checks the next record, of either form, by every rule, and takes it
 * when it breaks none: the grammar's state after it, init's values, its
 * fuel and its bytes are counted, and *out gets it.
 */
static smlm_trace_status_t
take(smlm_trace_reader_t *r, const candidate_t *c, smlm_trace_record_t *out)
{
	step_t next = { .ok = false };
	smlm_trace_refusal_rule_t rule = judge(r, c, &next);

	if (rule != 0)
		return (refuse(r, rule));
	if (c->rec.kind == SMLM_TRACE_KIND_INIT)
		take_init(r, c);
	if (c->rec.kind == SMLM_TRACE_KIND_RUN)
		r->fuel += u32(c, SMLM_TRACE_RUN_FUEL_OFFSET);
	if (c->rec.kind == SMLM_TRACE_KIND_LOAD)
		take_load(r, c);
	if (c->rec.kind == SMLM_TRACE_KIND_ENTRY)
		read_lists(c, r->lists);
	if (c->rec.kind == SMLM_TRACE_KIND_START)
		r->started = true;
	if (c->rec.kind == SMLM_TRACE_KIND_RESULT && r->in_load) {
		r->load_ok |= u32(c, SMLM_TRACE_RESULT_CODE_OFFSET) == SMLM_OK;
		r->in_load = false;
	}
	r->ctx = next.ctx;
	r->remain = next.remain;
	r->queue = next.queue;
	r->low = next.low;
	r->at = c->end;
	r->index++;
	*out = c->rec;
	return (SMLM_TRACE_STATUS_RECORD);
}

smlm_trace_status_t
smlm_trace_next(smlm_trace_reader_t *r, smlm_trace_record_t *out)
{
	size_t left;
	candidate_t c;

	if (r->status != SMLM_TRACE_STATUS_RECORD)
		return (r->status);
	left = r->size - r->at;
	if (left < SMLM_TRACE_HEADER_SIZE)
		return (finish(r, left, false));
	c = decode(r, r->bytes + r->at);
	if (left - SMLM_TRACE_HEADER_SIZE < c.rec.length)
		return (finish(r, left, false));
	c.end = r->at + SMLM_TRACE_HEADER_SIZE + c.rec.length;
	return (take(r, &c, out));
}

void
smlm_trace_text_reader_init(smlm_trace_text_reader_t *t,
    smlm_trace_mode_t mode, const uint8_t *bytes, size_t size,
    const smlm_trace_limits_t *limits, uint64_t line,
    const smlm_trace_engine_t *engine)
{
	smlm_trace_reader_init(&t->reader, mode, bytes, size, limits, engine);
	t->line_max = line;
}

/*
 * A line is read up to its newline, and only a line with its newline is
 * the text of a record; its length is judged before anything it holds, and
 * only a line within the limit is parsed (spec/trace).  A comment
 * or empty line is skipped and judged with the line read after it, or at
 * the end: a skipped line too long refuses that line as too long, and the
 * bytes the limit counts run to that line's end.
 */
smlm_trace_status_t
smlm_trace_text_next(smlm_trace_text_reader_t *t, smlm_trace_record_t *out)
{
	smlm_trace_reader_t *r = &t->reader;
	const uint8_t *line;
	size_t left, size;
	bool skipped_too_long = false;
	candidate_t c = { .too_long = true };

	if (r->status != SMLM_TRACE_STATUS_RECORD)
		return (r->status);
	for (;;) {
		line = r->bytes + r->at;
		left = r->size - r->at;
		size = 0;
		while (size < left && line[size] != SMLM_TRACE_TEXT_MARK_NEWLINE)
			size++;
		if (size == left)
			return (finish(r, left,
			    skipped_too_long || left > t->line_max));
		if (size > 0 && line[0] != SMLM_TRACE_TEXT_MARK_COMMENT)
			break;
		skipped_too_long |= size > t->line_max;
		r->at += size + 1;
	}
	if (size <= t->line_max && !skipped_too_long) {
		switch (smlm_trace_text_parse(line, size, (uint32_t)r->index,
		    t->record)) {
		case SMLM_TRACE_LINE_RECORD:
			c = decode(r, t->record);
			break;
		case SMLM_TRACE_LINE_UNKNOWN_KIND:
			c = (candidate_t){ .known = false };
			break;
		case SMLM_TRACE_LINE_MALFORMED:
			c = (candidate_t){ .known = true, .malformed = true };
			break;
		}
	}
	c.rec.index = r->index;
	c.end = r->at + size + 1;
	return (take(r, &c, out));
}

smlm_trace_refusal_rule_t
smlm_trace_refusal(const smlm_trace_reader_t *r, uint32_t *sequence)
{
	*sequence = r->refused_at;
	return (r->rule);
}

size_t
smlm_trace_offset(const smlm_trace_reader_t *r)
{
	return (r->at);
}

/* The first byte tells the forms apart: no text line starts with init's code. */
static_assert((int)SMLM_TRACE_KIND_INIT != (int)SMLM_TRACE_TEXT_MARK_COMMENT &&
    (int)SMLM_TRACE_KIND_INIT != (int)SMLM_TRACE_TEXT_MARK_NEWLINE &&
    (SMLM_TRACE_KIND_INIT < 'a' || SMLM_TRACE_KIND_INIT > 'z'),
    "init's kind code starts a line of the text form");

void
smlm_trace_either_init(smlm_trace_either_t *r, smlm_trace_mode_t mode,
    const uint8_t *bytes, size_t size, const smlm_trace_limits_t *limits,
    uint64_t line, const smlm_trace_engine_t *engine)
{
	r->binary = size > 0 && bytes[0] == SMLM_TRACE_KIND_INIT;
	if (r->binary)
		smlm_trace_reader_init(&r->text.reader, mode, bytes, size,
		    limits, engine);
	else
		smlm_trace_text_reader_init(&r->text, mode, bytes, size, limits,
		    line, engine);
}

smlm_trace_status_t
smlm_trace_either_next(smlm_trace_either_t *r, smlm_trace_record_t *out)
{
	return (r->binary ? smlm_trace_next(&r->text.reader, out) :
	    smlm_trace_text_next(&r->text, out));
}

const smlm_trace_reader_t *
smlm_trace_either_reader(const smlm_trace_either_t *r)
{
	return (&r->text.reader);
}

const char *
smlm_trace_refusal_name(smlm_trace_refusal_rule_t rule)
{
#define	NAME(member, name)	case member: return (#name);
	switch (rule) {
	SMLM_TRACE_REFUSAL_RULE_LIST(NAME)
	default:
		return (NULL);
	}
#undef NAME
}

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

void
smlm_trace_init_config(const uint8_t *init, smlm_config_t *cfg,
    uint32_t *tick_hz, uint32_t *classes)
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
	/* No record states the tables of kinds and of devices. */
	cfg->kinds = NULL;
	cfg->devices = NULL;
	cfg->kind_count = cfg->device_count = 0;
	*tick_hz = (uint32_t)smlm_trace_field(&rec,
	    SMLM_TRACE_INIT_TICK_HZ_OFFSET, SMLM_TRACE_INIT_TICK_HZ_SIZE);
	*classes = (uint32_t)smlm_trace_field(&rec,
	    SMLM_TRACE_INIT_ARENA_CLASSES_OFFSET,
	    SMLM_TRACE_INIT_ARENA_CLASSES_SIZE);
}
#undef CONFIG_FIELD

/* Every member of smlm_config_t is given by smlm_trace_init_config(). */
#define	CONFIG(m)	sizeof(((smlm_config_t *)0)->m)
static_assert(sizeof(smlm_config_t) == CONFIG(period) + CONFIG(fast_bytes) +
    CONFIG(normal_bytes) + CONFIG(dma_bytes) + CONFIG(apps) + CONFIG(queues) +
    CONFIG(queue_records) + CONFIG(service_cap) + CONFIG(options) +
    CONFIG(kinds) + CONFIG(devices) + CONFIG(kind_count) +
    CONFIG(device_count),
    "smlm_trace_init_config() gives every member of smlm_config_t");
#undef CONFIG
