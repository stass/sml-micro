/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The CRC-32 of the run format and the reader of the runner's line.  The
 * reader tries each kind the runner sends against the line's bytes, in the
 * order of its fields as the run format gives them: the tag, then for each field
 * one space and the form's exact count of lower-case hex digits, then the
 * newline as the line's last byte.  A runner's line has one value and its
 * checksum last; any other shape of the tables refuses every line rather
 * than reading one wrongly.
 */

#include "run_line.h"

enum {
	LINE_BYTES = SMLM_RUN_RUNNER_LINE_BYTES,
	/* The widest value a field may hold: 64 bits of hex. */
	VALUE_DIGITS = 16,
};

smlm_run_crc_t
smlm_run_crc_begin(void)
{
	return ((smlm_run_crc_t){ .state = SMLM_RUN_CRC_INITIAL });
}

/* Bitwise, reflected: the polynomial is the spec's, already reflected. */
smlm_run_crc_t
smlm_run_crc_add(smlm_run_crc_t crc, const uint8_t *bytes, size_t length)
{
	uint32_t state = crc.state;

	for (size_t i = 0; i < length; i++) {
		state ^= bytes[i];
		for (int bit = 0; bit < 8; bit++)
			state = (state >> 1) ^
			    ((state & 1u) != 0 ? SMLM_RUN_CRC_POLYNOMIAL : 0u);
	}
	return ((smlm_run_crc_t){ .state = state });
}

uint32_t
smlm_run_crc_end(smlm_run_crc_t crc)
{
	return (crc.state ^ SMLM_RUN_CRC_FINAL_XOR);
}

/* The value of a lower-case hex digit, or -1. */
static int
hex_digit(uint8_t c)
{
	if (c >= '0' && c <= '9')
		return (c - '0');
	if (c >= 'a' && c <= 'f')
		return (c - 'a' + 10);
	return (-1);
}

/* Whether the C strings a and b are equal. */
static bool
same_text(const char *a, const char *b)
{
	while (*a != '\0' && *a == *b) {
		a++;
		b++;
	}
	return (*a == *b);
}

/* Whether kind's checksum covers its own line, as a runner's line's does. */
static bool
checksum_covers_line(smlm_run_line_kind_t kind)
{
#define	SMLM_RUN_LINE_CHECKSUM_MEMBER(e, n)	e,
	static const smlm_run_checksum_t checksums[] = {
		SMLM_RUN_CHECKSUM_LIST(SMLM_RUN_LINE_CHECKSUM_MEMBER)
	};
#undef SMLM_RUN_LINE_CHECKSUM_MEMBER
	smlm_run_checksum_info_t info;

	for (size_t i = 0; i < sizeof(checksums) / sizeof(checksums[0]); i++)
		if (smlm_run_checksum_lookup(checksums[i], &info) &&
		    info.kind == kind)
			return (same_text(info.covers, "line"));
	return (false);
}

/* The form of kind's field at position, or false when it has none. */
static bool
field_form(smlm_run_line_kind_t kind, uint8_t position,
    smlm_run_form_info_t *form)
{
#define	SMLM_RUN_LINE_FIELD_MEMBER(e, n)	e,
	static const smlm_run_line_field_t fields[] = {
		SMLM_RUN_LINE_FIELD_LIST(SMLM_RUN_LINE_FIELD_MEMBER)
	};
#undef SMLM_RUN_LINE_FIELD_MEMBER
	smlm_run_line_field_info_t info;

	for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); i++)
		if (smlm_run_line_field_lookup(fields[i], &info) &&
		    info.kind == kind && info.position == position)
			return (smlm_run_form_lookup(info.form, form));
	return (false);
}

/*
 * Reads line as a line of kind.  False when its bytes are not of that
 * kind's form; else *taken holds the kind, its value and whether its
 * checksum is that of its bytes.
 */
static bool
read_kind(const uint8_t *line, smlm_run_line_kind_t kind,
    smlm_run_taken_t *taken)
{
	smlm_run_line_kind_info_t info;
	smlm_run_form_info_t form;
	size_t at = 0, checksum_at = 0;
	uint64_t value = 0, checksum = 0;
	unsigned values = 0;
	uint8_t position = 1;

	if (!smlm_run_line_kind_lookup(kind, &info) ||
	    info.from != SMLM_RUN_DIRECTION_RUNNER ||
	    !checksum_covers_line(kind))
		return (false);
	for (const char *c = info.tag; *c != '\0'; c++, at++)
		if (at >= LINE_BYTES || line[at] != (uint8_t)*c)
			return (false);
	for (; field_form(kind, position, &form); position++) {
		uint64_t v = 0;

		if (form.digits == 0 || form.digits > VALUE_DIGITS ||
		    at >= LINE_BYTES || line[at] != ' ' ||
		    form.digits > LINE_BYTES - at - 1)
			return (false);
		at++;
		if (values == 1) {
			/* The value is read; this field must be the checksum. */
			checksum_at = at;
		}
		for (uint8_t d = 0; d < form.digits; d++, at++) {
			int digit = hex_digit(line[at]);

			if (digit < 0)
				return (false);
			v = (v << 4) | (uint64_t)digit;
		}
		if (values == 0)
			value = v;
		else
			checksum = v;
		values++;
	}
	if (values != 2 || at != LINE_BYTES - 1 || line[at] != '\n' ||
	    checksum > UINT32_MAX)
		return (false);
	*taken = (smlm_run_taken_t){
		.accepted = smlm_run_crc_end(smlm_run_crc_add(
		    smlm_run_crc_begin(), line, checksum_at)) == checksum,
		.why = SMLM_RUN_REFUSAL_CHECKSUM,
		.kind = kind,
		.value = value,
	};
	return (true);
}

smlm_run_taken_t
smlm_run_take(const uint8_t line[static SMLM_RUN_RUNNER_LINE_BYTES])
{
#define	SMLM_RUN_LINE_KIND_MEMBER(e, n)	e,
	static const smlm_run_line_kind_t kinds[] = {
		SMLM_RUN_LINE_KIND_LIST(SMLM_RUN_LINE_KIND_MEMBER)
	};
#undef SMLM_RUN_LINE_KIND_MEMBER
	smlm_run_taken_t taken;

	for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); i++)
		if (read_kind(line, kinds[i], &taken))
			return (taken);
	return ((smlm_run_taken_t){ .why = SMLM_RUN_REFUSAL_FORM });
}
