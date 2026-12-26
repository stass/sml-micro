/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of two kinds with strings of bytes: a string's row has its sort and
 * the range of its length, a number's neither, and the one kind that may be a
 * setting says so.
 */

#include <stdio.h>

#include "smlm_kind_Radio_name.h"
#include "smlm_kind_Radio_value.h"
#include "smlm_kinds.h"

#define	REQUIRE(condition) do {						\
	if (!(condition)) {						\
		fprintf(stderr, "radio.c:%d: %s\n", __LINE__, #condition); \
		return (1);						\
	}								\
} while (0)

static bool
is_row(const smlm_parameter_t *row, smlm_sort_t sort, int64_t least,
    int64_t greatest, uint32_t identity)
{
	return (row->sort == sort && row->least == least &&
	    row->greatest == greatest && row->identity == identity);
}

int
main(void)
{
	const smlm_kind_t *name = &smlm_kinds_table[SMLM_KINDS_KIND_Radio_name];
	const smlm_kind_t *value = &smlm_kinds_table[SMLM_KINDS_KIND_Radio_value];

	REQUIRE(name->setting == 1 && value->setting == 0);
	REQUIRE(name->parameter_count == 2 && value->parameter_count == 2);
	REQUIRE(is_row(&name->parameters[SMLM_KINDS_PARAMETER_Radio_name_channel],
	    SMLM_SORT_NUMBER, 0, 255, 0));
	REQUIRE(is_row(&name->parameters[SMLM_KINDS_PARAMETER_Radio_name_text],
	    SMLM_SORT_STRING, 0, 29, 0));
	REQUIRE(is_row(&value->parameters[SMLM_KINDS_PARAMETER_Radio_value_id],
	    SMLM_SORT_STRING, 2, 16, 1));
	REQUIRE(is_row(&value->parameters[SMLM_KINDS_PARAMETER_Radio_value_first],
	    SMLM_SORT_STRING, 1, SMLM_STRING_BYTES_MAX, 0));
	REQUIRE(SMLM_KINDS_LEAST_Radio_value_id == 2 &&
	    SMLM_KINDS_GREATEST_Radio_value_id == 16);
	return (0);
}
