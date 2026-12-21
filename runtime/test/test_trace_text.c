/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The text form's reader and printer (src/trace_text.h, the text reader of
 * src/trace_reader.h) against spec/trace's text form: every text vector
 * generated from its cases (tools/gen/trace_vectors.rb) reads as the
 * spec's model reads it; every record a text vector holds prints as the
 * line it was read from; every record a binary vector holds prints as a
 * line the text reader reads back to the same bytes; and the bounds no
 * vector reaches (a value at its width's end, carried bytes at max_carry
 * and one past, a printer short of room) hold.
 */

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "fuzz_trace.h"
#include "smlm_trace_vectors.h"
#include "trace_reader.h"
#include "trace_text.h"
#include "unit.h"

/* got == want, both unsigned. */
#define	CHECK_U(unit, got, want)					\
	SMLM_CHECK(unit, (uint64_t)(got) == (uint64_t)(want))

static uint64_t
required(void *ctx, const uint8_t *init)
{
	(void)init;
	return (*(const uint64_t *)ctx);
}

/* The text reader's storage, and room for a line and a whole trace. */
static smlm_trace_text_reader_t reader;
static uint8_t line[2 * SMLM_TRACE_RECORD_BYTES_MAX + 4096];
static uint8_t text[1u << 16];

static void
fail(smlm_unit_t *unit, int at, const char *name, const char *what)
{
	char message[200];

	snprintf(message, sizeof(message), "%s: %s", name, what);
	smlm_unit_fail(unit, __FILE__, at, message);
}

/* Starts the text reader on size bytes with v's limits and engine. */
static void
start(const smlm_trace_vector_t *v, const uint8_t *bytes, size_t size,
    const smlm_trace_limits_t *limits, uint64_t line_limit, uint64_t *need)
{
	smlm_trace_engine_t engine = {
		.cost_profile = v->cost_profile,
		.event_bytes = v->event_bytes,
		.required = required,
		.ctx = need,
	};

	*need = v->requires;
	smlm_trace_text_reader_init(&reader, v->mode, bytes, size, limits,
	    line_limit, &engine);
}

/*
 * Every text vector reads as the model reads its case, and every record it
 * hands on prints as the line it was read from.
 */
static void
test_text_vectors(smlm_unit_t *unit)
{
	for (size_t i = 0; i < SMLM_TRACE_TEXT_VECTOR_COUNT; i++) {
		const smlm_trace_vector_t *v = &smlm_trace_text_vectors[i];
		smlm_trace_record_t rec;
		smlm_trace_status_t status;
		smlm_trace_refusal_rule_t rule = 0;
		uint32_t sequence = 0;
		uint64_t need;

		start(v, v->bytes, v->size, &v->limits, v->line, &need);
		while ((status = smlm_trace_text_next(&reader, &rec)) ==
		    SMLM_TRACE_STATUS_RECORD) {
			size_t n = smlm_trace_text_print(&rec, line,
			    sizeof(line));
			size_t end = smlm_trace_offset(&reader.reader);

			/* Its line ends where the reader stands. */
			if (n > end || memcmp(line, v->bytes + end - n, n) != 0 ||
			    (end > n && v->bytes[end - n - 1] != '\n')) {
				fail(unit, __LINE__, v->name,
				    "a record prints as another line");
				break;
			}
		}
		if (status == SMLM_TRACE_STATUS_REFUSED)
			rule = smlm_trace_refusal(&reader.reader, &sequence);
		if (status != v->reading || rule != v->rule ||
		    sequence != v->sequence) {
			char what[120];

			snprintf(what, sizeof(what),
			    "status %d rule %d at %u, want %d %d at %u",
			    status, rule, sequence, v->reading, v->rule,
			    v->sequence);
			fail(unit, __LINE__, v->name, what);
		}
		CHECK_U(unit, smlm_trace_text_next(&reader, &rec), status);
	}
}

static const smlm_trace_vector_t *
text_vector(const char *name)
{
	for (size_t i = 0; i < SMLM_TRACE_TEXT_VECTOR_COUNT; i++)
		if (strcmp(smlm_trace_text_vectors[i].name, name) == 0)
			return (&smlm_trace_text_vectors[i]);
	return (NULL);
}

/*
 * Comment and empty lines are no records: the text case with them reads as
 * the same records, in the same order, as the case without them.
 */
static void
test_skipped_lines_same_records(smlm_unit_t *unit)
{
	const smlm_trace_vector_t *plain = text_vector("text");
	const smlm_trace_vector_t *commented = text_vector("text_comments");
	static smlm_trace_text_reader_t other;
	static uint8_t other_line[sizeof(line)];
	smlm_trace_record_t a, b;
	smlm_trace_status_t sa, sb;
	uint64_t need_plain, need_commented;
	size_t records = 0;

	SMLM_CHECK(unit, plain != NULL && commented != NULL);
	if (plain == NULL || commented == NULL)
		return;
	SMLM_CHECK(unit, commented->size > plain->size);
	start(plain, plain->bytes, plain->size, &plain->limits, plain->line,
	    &need_plain);
	other = reader;
	start(commented, commented->bytes, commented->size,
	    &commented->limits, commented->line, &need_commented);
	for (;;) {
		size_t n, m;

		sa = smlm_trace_text_next(&other, &a);
		sb = smlm_trace_text_next(&reader, &b);
		CHECK_U(unit, sb, sa);
		if (sa != SMLM_TRACE_STATUS_RECORD || sb != sa)
			break;
		n = smlm_trace_text_print(&a, line, sizeof(line));
		m = smlm_trace_text_print(&b, other_line, sizeof(other_line));
		SMLM_CHECK(unit, n > 0 && n == m &&
		    memcmp(line, other_line, n) == 0);
		records++;
	}
	CHECK_U(unit, sa, SMLM_TRACE_STATUS_COMPLETE);
	SMLM_CHECK(unit, records > 0);
}

/*
 * Binary -> text -> binary: the records a binary vector's reading hands
 * on, printed one a line, read back by the text reader as the same bytes,
 * header and payload.
 */
static void
test_binary_round_trip(smlm_unit_t *unit)
{
	for (size_t i = 0; i < SMLM_TRACE_VECTOR_COUNT; i++) {
		const smlm_trace_vector_t *v = &smlm_trace_vectors[i];
		smlm_trace_limits_t limits = v->limits;
		smlm_trace_engine_t engine = {
			.cost_profile = v->cost_profile,
			.event_bytes = v->event_bytes,
			.required = required,
			.ctx = &(uint64_t){ v->requires },
		};
		smlm_trace_reader_t r;
		smlm_trace_record_t recs[64], back;
		size_t size = 0, records = 0;
		uint64_t need;

		smlm_trace_reader_init(&r, v->mode, v->bytes, v->size,
		    &v->limits, &engine);
		while (records < sizeof(recs) / sizeof(recs[0]) &&
		    smlm_trace_next(&r, &recs[records]) ==
		    SMLM_TRACE_STATUS_RECORD) {
			size_t n = smlm_trace_text_print(&recs[records],
			    text + size, sizeof(text) - size);

			SMLM_CHECK(unit, n > 0 && n <= sizeof(text) - size);
			if (n == 0 || n > sizeof(text) - size)
				return;
			size += n;
			records++;
		}
		/* Every record the vector holds is round-tripped. */
		SMLM_CHECK(unit, records < sizeof(recs) / sizeof(recs[0]));
		limits.bytes = sizeof(text);
		start(v, text, size, &limits, sizeof(text), &need);
		for (size_t k = 0; k < records; k++) {
			/* The binary record's bytes, header first. */
			const uint8_t *h = recs[k].payload -
			    SMLM_TRACE_HEADER_SIZE;

			if (smlm_trace_text_next(&reader, &back) !=
			    SMLM_TRACE_STATUS_RECORD) {
				fail(unit, __LINE__, v->name,
				    "a printed record does not read back");
				break;
			}
			if (back.length != recs[k].length ||
			    memcmp(reader.record, h, SMLM_TRACE_HEADER_SIZE +
			    back.length) != 0)
				fail(unit, __LINE__, v->name,
				    "a record reads back as other bytes");
		}
	}
}

/* Reads bytes as a trace like the text case's; gives the refusal or 0. */
static smlm_trace_refusal_rule_t
refusal_of(const char *bytes, size_t size, uint64_t line_limit,
    uint32_t *sequence)
{
	const smlm_trace_vector_t *v = &smlm_trace_text_vectors[0];
	smlm_trace_limits_t limits = v->limits;
	smlm_trace_record_t rec;
	smlm_trace_status_t status;
	uint64_t need;

	limits.bytes = UINT64_MAX;
	start(v, (const uint8_t *)bytes, size, &limits, line_limit, &need);
	while ((status = smlm_trace_text_next(&reader, &rec)) ==
	    SMLM_TRACE_STATUS_RECORD)
		;
	if (status != SMLM_TRACE_STATUS_REFUSED)
		return (0);
	return (smlm_trace_refusal(&reader.reader, sequence));
}

/*
 * A record line of n carried bytes as the first line: past max_carry it is
 * no record (malformed_line); at max_carry it is one, which is not init
 * (missing_init), so only the hex form's bound tells the two apart.
 */
static void
test_carried_bound(smlm_unit_t *unit)
{
	static const char head[] = "record at=0 queue=0 event=";
	static char big[sizeof(head) + 2 * SMLM_TRACE_RECORD_BYTES_MAX];
	uint32_t sequence = 99;
	size_t n = sizeof(head) - 1;

	memcpy(big, head, n);
	for (size_t count = SMLM_TRACE_RECORD_MAX_CARRY;
	    count <= SMLM_TRACE_RECORD_MAX_CARRY + 1u; count++) {
		memset(big + n, 'a', 2 * count);
		big[n + 2 * count] = '\n';
		CHECK_U(unit, refusal_of(big, n + 2 * count + 1, UINT64_MAX,
		    &sequence),
		    count > SMLM_TRACE_RECORD_MAX_CARRY ?
		    SMLM_TRACE_REFUSAL_RULE_MALFORMED_LINE :
		    SMLM_TRACE_REFUSAL_RULE_MISSING_INIT);
		CHECK_U(unit, sequence, 0);
	}
}

/* A value at the end of its width is a value; one past it is not. */
static void
test_width_ends(smlm_unit_t *unit)
{
	static const char max[] = "start at=18446744073709551615";
	static const char past[] = "run at=0 fuel=4294967296 deadline=0";
	static const char u32[] = "run at=0 fuel=4294967295 deadline=0";
	static uint8_t record[SMLM_TRACE_RECORD_BYTES_MAX];
	/* The header's bytes, read by smlm_trace_field() as a payload is. */
	const smlm_trace_record_t head = {
		.payload = record,
		.length = SMLM_TRACE_HEADER_SIZE,
	};

	CHECK_U(unit, smlm_trace_text_parse((const uint8_t *)max,
	    sizeof(max) - 1, 0, record), SMLM_TRACE_LINE_RECORD);
	CHECK_U(unit, smlm_trace_field(&head, SMLM_TRACE_HEADER_FUEL_OFFSET,
	    SMLM_TRACE_HEADER_FUEL_SIZE), UINT64_MAX);
	CHECK_U(unit, smlm_trace_text_parse((const uint8_t *)past,
	    sizeof(past) - 1, 0, record), SMLM_TRACE_LINE_MALFORMED);
	CHECK_U(unit, smlm_trace_text_parse((const uint8_t *)u32,
	    sizeof(u32) - 1, 0, record), SMLM_TRACE_LINE_RECORD);
}

/*
 * The printer gives the line's length whatever its room, writes no byte
 * past it, and prints nothing for a kind no line names.
 */
static void
test_print_room(smlm_unit_t *unit)
{
	static const char want[] = "run at=7 fuel=100 deadline=500\n";
	uint8_t payload[SMLM_TRACE_RUN_SIZE];
	uint8_t out[sizeof(want)];
	smlm_trace_record_t rec = {
		.kind = SMLM_TRACE_KIND_RUN,
		.fuel = 7,
		.payload = payload,
		.length = SMLM_TRACE_RUN_SIZE,
	};

	smlm_trace_put_run(payload,
	    &(smlm_trace_run_fields_t){ .fuel = 100, .deadline = 500 });
	memset(out, 0xEE, sizeof(out));
	CHECK_U(unit, smlm_trace_text_print(&rec, out, 4), sizeof(want) - 1);
	SMLM_CHECK(unit, memcmp(out, want, 4) == 0 && out[4] == 0xEE);
	CHECK_U(unit, smlm_trace_text_print(&rec, out, sizeof(out)),
	    sizeof(want) - 1);
	SMLM_CHECK(unit, memcmp(out, want, sizeof(want) - 1) == 0);
	rec.kind = (smlm_trace_kind_t)UINT8_MAX;
	CHECK_U(unit, smlm_trace_text_print(&rec, out, sizeof(out)), 0);
}

/* The corpus the fuzz target starts from keeps its promises too. */
static void
test_text_vectors_fuzz(smlm_unit_t *unit)
{
	(void)unit;
	for (size_t i = 0; i < SMLM_TRACE_TEXT_VECTOR_COUNT; i++)
		smlm_fuzz_trace(smlm_trace_text_vectors[i].bytes,
		    smlm_trace_text_vectors[i].size);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_text_vectors),
	SMLM_UNIT_CASE(test_skipped_lines_same_records),
	SMLM_UNIT_CASE(test_binary_round_trip),
	SMLM_UNIT_CASE(test_carried_bound),
	SMLM_UNIT_CASE(test_width_ends),
	SMLM_UNIT_CASE(test_print_room),
	SMLM_UNIT_CASE(test_text_vectors_fuzz),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
