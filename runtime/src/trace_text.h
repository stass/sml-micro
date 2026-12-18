/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The text form of a trace or a schedule (design section 17, "Replaying";
 * the spelling is spec/trace's Part 3, its fields generated into
 * smlm_trace.h as smlm_trace_text_field()): one record a line, the kind's
 * name, then for each field in order the separator, the field's text name,
 * the assign mark and its value, then the newline.  The text reader skips
 * comment lines (first byte the comment mark) and empty lines before it
 * hands a line here; the printer writes neither.
 *
 * smlm_trace_text_parse() reads one line as the record it is the text of
 * and writes that record in the binary form; the text reader
 * (smlm_trace_text_next(), trace_reader.h) then checks it by the rules
 * that check a binary record, so the text form adds no check but its own
 * two refusals.  smlm_trace_text_print() is the inverse: a record has one
 * spelling, so printing the record a line gave gives the line back.
 *
 * A line is untrusted input.  The parser reads only the bytes it is given,
 * checks every value against its field's width and form before storing
 * it, and writes no byte past SMLM_TRACE_RECORD_BYTES_MAX.  The printer
 * copies no byte of a record into its text: it writes the generated names
 * of kinds, fields and codes, decimal digits and lowercase hex digits, so
 * its output is printable ASCII and needs no escaping, whatever the record
 * holds.  Neither allocates, calls out or keeps state.
 */

#ifndef SMLM_TRACE_TEXT_H
#define SMLM_TRACE_TEXT_H

#include <stddef.h>
#include <stdint.h>

#include "trace_reader.h"

/* What a line is the text of. */
typedef enum smlm_trace_line {
	/* A record of a closed kind, written out. */
	SMLM_TRACE_LINE_RECORD = 1,
	/* Nothing a reader knows: its first word names no closed kind. */
	SMLM_TRACE_LINE_UNKNOWN_KIND,
	/* No record of the kind its first word names (malformed_line). */
	SMLM_TRACE_LINE_MALFORMED,
} smlm_trace_line_t;

/*
 * Reads the size bytes at line, without its newline, as the text of the
 * record of this sequence number.  For SMLM_TRACE_LINE_RECORD, record
 * (SMLM_TRACE_RECORD_BYTES_MAX bytes) holds the record in the binary form:
 * the header the line derives (its kind, a zero byte, the length its values
 * give, sequence) and writes (its fuel count), then the payload.
 * Otherwise record holds nothing to read.
 */
smlm_trace_line_t smlm_trace_text_parse(const uint8_t *line, size_t size,
	    uint32_t sequence, uint8_t *record);

/*
 * Writes the line of rec, a record a reader accepted, newline included,
 * into the cap bytes at out, and gives its length; writes only the first
 * cap bytes when the line is longer, so a caller compares the length with
 * cap.  Gives 0, writing nothing, for a kind no line names.
 */
size_t	smlm_trace_text_print(const smlm_trace_record_t *rec, uint8_t *out,
	    size_t cap);

#endif /* !SMLM_TRACE_TEXT_H */
