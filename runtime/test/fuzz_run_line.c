/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "fuzz_run_line.h"

#include <stdlib.h>
#include <string.h>

enum { LINE_BYTES = SMLM_RUN_RUNNER_LINE_BYTES };

/* The digit count of kind's field at position, or 0 when it has none. */
static unsigned
digits_at(smlm_run_line_kind_t kind, uint8_t position)
{
#define	MEMBER(e, n)	e,
	static const smlm_run_line_field_t fields[] = {
		SMLM_RUN_LINE_FIELD_LIST(MEMBER)
	};
#undef MEMBER
	smlm_run_line_field_info_t info;
	smlm_run_form_info_t form;

	for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); i++)
		if (smlm_run_line_field_lookup(fields[i], &info) &&
		    info.kind == kind && info.position == position &&
		    smlm_run_form_lookup(info.form, &form))
			return (form.digits);
	return (0);
}

/* Appends value as count lower-case hex digits at *at, if they fit. */
static bool
put_hex(uint8_t *line, size_t *at, uint64_t value, unsigned count)
{
	static const char hex[] = "0123456789abcdef";

	if (count == 0 || count > 16 || count > LINE_BYTES - *at)
		return (false);
	for (unsigned d = count; d > 0; d--)
		line[(*at)++] = (uint8_t)hex[(value >> (4 * (d - 1))) & 0xfu];
	return (true);
}

bool
smlm_fuzz_run_line_encode(smlm_run_line_kind_t kind, uint64_t value,
    uint8_t line[static SMLM_RUN_RUNNER_LINE_BYTES])
{
	smlm_run_line_kind_info_t info;
	unsigned value_digits = digits_at(kind, 1);
	unsigned sum_digits = digits_at(kind, 2);
	size_t at, tag;
	uint32_t sum;

	if (!smlm_run_line_kind_lookup(kind, &info) ||
	    info.from != SMLM_RUN_DIRECTION_RUNNER || digits_at(kind, 3) != 0)
		return (false);
	tag = strlen(info.tag);
	if (tag + 2 > LINE_BYTES ||
	    (value_digits < 16 && value >> (4 * value_digits) != 0))
		return (false);
	memcpy(line, info.tag, tag);
	at = tag;
	line[at++] = ' ';
	if (!put_hex(line, &at, value, value_digits) || at >= LINE_BYTES)
		return (false);
	line[at++] = ' ';
	sum = smlm_run_crc_end(smlm_run_crc_add(smlm_run_crc_begin(), line,
	    at));
	if (!put_hex(line, &at, sum, sum_digits) || at != LINE_BYTES - 1)
		return (false);
	line[at] = '\n';
	return (true);
}

/* Where the checksum's first digit stands in a line of kind. */
static size_t
checksum_at(smlm_run_line_kind_t kind)
{
	smlm_run_line_kind_info_t info;

	if (!smlm_run_line_kind_lookup(kind, &info))
		abort();
	return (strlen(info.tag) + 1 + digits_at(kind, 1) + 1);
}

void
smlm_fuzz_run_line(const uint8_t *data, size_t size)
{
	uint8_t line[LINE_BYTES] = { 0 };
	uint8_t want[LINE_BYTES];
	smlm_run_taken_t taken;
	size_t sum;

	memcpy(line, data, size < LINE_BYTES ? size : LINE_BYTES);
	taken = smlm_run_take(line);
	if (taken.accepted) {
		if (!smlm_fuzz_run_line_encode(taken.kind, taken.value, want) ||
		    memcmp(line, want, LINE_BYTES) != 0)
			abort();
		return;
	}
	if (taken.why == SMLM_RUN_REFUSAL_FORM)
		return;
	if (taken.why != SMLM_RUN_REFUSAL_CHECKSUM ||
	    !smlm_fuzz_run_line_encode(taken.kind, taken.value, want))
		abort();
	sum = checksum_at(taken.kind);
	if (memcmp(line, want, sum) != 0 ||
	    line[LINE_BYTES - 1] != want[LINE_BYTES - 1] ||
	    memcmp(line + sum, want + sum, LINE_BYTES - 1 - sum) == 0)
		abort();
}

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_fuzz_run_line(data, size);
	return (0);
}
