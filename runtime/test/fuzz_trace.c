/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The trace reader's fuzz target (fuzz_trace.h) and its libFuzzer entry.
 * The input is read in both forms, as a trace and as a schedule.  Every
 * record either reader hands on must be whole and of a known kind at its
 * length, the reading must end with its refusal at the next record, and
 * the text form must round trip: a record the binary reader accepted
 * prints as a line that parses back to the same bytes, and a record the
 * text reader accepted prints as exactly the line it was read from.  The
 * engine is that of the cases of spec/trace (cost profile 1, records of 16
 * bytes), whatever the shipped profile, so the corpus of their vectors
 * reaches past init.
 */

#include "fuzz_trace.h"

#include <stdlib.h>
#include <string.h>

#include "trace_reader.h"
#include "trace_text.h"

static const smlm_trace_limits_t limits = {
	.bytes = 1u << 20, .records = 4096, .memory = 65536, .fuel = 1000000,
	.loads = 4,
};

static uint64_t
required(void *ctx, const uint8_t *init)
{
	(void)ctx;
	(void)init;
	return (4096);
}

static const smlm_trace_engine_t engine = {
	.cost_profile = 1, .event_bytes = 16, .required = required,
};

/* The longest line a record prints as: its bytes as hex, and names. */
static uint8_t printed[2 * SMLM_TRACE_RECORD_BYTES_MAX + 4096];
static uint8_t parsed[SMLM_TRACE_RECORD_BYTES_MAX];
static smlm_trace_text_reader_t text_reader;

/* A handed-on record is whole, of a known kind, at its kind's length. */
static void
check_record(const smlm_trace_record_t *rec, uint64_t index)
{
	smlm_trace_kind_info_t info;

	if (rec->index != index ||
	    !smlm_trace_kind_lookup((uint8_t)rec->kind, &info) ||
	    rec->length != info.fixed_bytes +
	    (info.carries ? engine.event_bytes : 0) ||
	    index >= limits.records)
		abort();
}

/* The reading ends with its refusal at the record after the last. */
static void
check_end(const smlm_trace_reader_t *r, smlm_trace_status_t status,
    uint64_t n)
{
	uint32_t sequence;
	smlm_trace_refusal_rule_t rule;

	if (status != SMLM_TRACE_STATUS_REFUSED)
		return;
	rule = smlm_trace_refusal(r, &sequence);
	if (rule < 1 || rule > SMLM_TRACE_REFUSAL_RULE_COUNT ||
	    sequence != (uint32_t)n)
		abort();
}

/* rec prints as a line that parses back to rec's own bytes, header first. */
static void
check_printed(const smlm_trace_record_t *rec, const uint8_t *header)
{
	size_t n = smlm_trace_text_print(rec, printed, sizeof(printed));

	if (n < 1 || n > sizeof(printed) || printed[n - 1] != '\n' ||
	    smlm_trace_text_parse(printed, n - 1, rec->sequence, parsed) !=
	    SMLM_TRACE_LINE_RECORD ||
	    memcmp(parsed, header, SMLM_TRACE_HEADER_SIZE) != 0 ||
	    memcmp(parsed + SMLM_TRACE_HEADER_SIZE, rec->payload,
	    rec->length) != 0)
		abort();
}

static void
read_binary(smlm_trace_mode_t mode, const uint8_t *data, size_t size)
{
	smlm_trace_reader_t r;
	smlm_trace_record_t rec;
	smlm_trace_status_t status;
	const uint8_t *end = data + size;
	uint64_t n = 0;

	smlm_trace_reader_init(&r, mode, data, size, &limits, &engine);
	while ((status = smlm_trace_next(&r, &rec)) ==
	    SMLM_TRACE_STATUS_RECORD) {
		if (rec.payload < data + SMLM_TRACE_HEADER_SIZE ||
		    rec.length > (size_t)(end - rec.payload))
			abort();
		check_record(&rec, n++);
		check_printed(&rec, rec.payload - SMLM_TRACE_HEADER_SIZE);
	}
	if (smlm_trace_next(&r, &rec) != status)
		abort();
	check_end(&r, status, n);
}

/* Reads the input as text, each line within line_max bytes or refused. */
static void
read_text(smlm_trace_mode_t mode, const uint8_t *data, size_t size,
    uint64_t line_max)
{
	smlm_trace_text_reader_t *t = &text_reader;
	smlm_trace_record_t rec;
	smlm_trace_status_t status;
	size_t at = 0;
	uint64_t n = 0;

	smlm_trace_text_reader_init(t, mode, data, size, &limits, line_max,
	    &engine);
	while ((status = smlm_trace_text_next(t, &rec)) ==
	    SMLM_TRACE_STATUS_RECORD) {
		const uint8_t *newline;
		size_t line;

		/* Lines skipped before the record's: comments, empty lines. */
		while ((newline = memchr(data + at, '\n', size - at)) != NULL &&
		    (newline == data + at || data[at] == '#'))
			at = (size_t)(newline - data) + 1;
		if (newline == NULL || rec.payload != t->record +
		    SMLM_TRACE_HEADER_SIZE)
			abort();
		line = (size_t)(newline - (data + at)) + 1;
		check_record(&rec, n++);
		if (smlm_trace_text_print(&rec, printed, sizeof(printed)) !=
		    line || memcmp(printed, data + at, line) != 0 ||
		    smlm_trace_offset(&t->reader) != at + line)
			abort();
		at += line;
	}
	if (smlm_trace_text_next(t, &rec) != status)
		abort();
	check_end(&t->reader, status, n);
}

void
smlm_fuzz_trace(const uint8_t *data, size_t size)
{
	read_binary(SMLM_TRACE_MODE_TRACE, data, size);
	read_binary(SMLM_TRACE_MODE_SCHEDULE, data, size);
	/* A line limit of the cases', and none, so the parser sees any line. */
	read_text(SMLM_TRACE_MODE_TRACE, data, size, 256);
	read_text(SMLM_TRACE_MODE_SCHEDULE, data, size, 256);
	read_text(SMLM_TRACE_MODE_TRACE, data, size, UINT64_MAX);
}

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_fuzz_trace(data, size);
	return (0);
}
