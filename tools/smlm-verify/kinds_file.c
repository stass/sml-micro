/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of a file of kinds: kinds_file.h.
 */

#include <stdlib.h>
#include <string.h>

#include "devices.h"
#include "kinds_file.h"
#include "load.h"
#include "smlm_image.h"

static_assert(sizeof(smlm_operation_t) == SMLM_IMAGE_KIND_TABLE_OPERATION_SIZE,
    "the rows of a file take the room of the table's");

/* What is left of the file. */
typedef struct {
	const uint8_t	*at;
	size_t		 left;
} rest_t;

static const uint8_t	*part(rest_t *rest, size_t bytes);
static const char	*read_kinds(rest_t *rest, kinds_table_t *table);

/* The next bytes of the file, or NULL where it has fewer. */
static const uint8_t *
part(rest_t *rest, size_t bytes)
{
	const uint8_t *at = rest->at;

	if (rest->left < bytes)
		return (NULL);
	rest->at += bytes;
	rest->left -= bytes;
	return (at);
}

/*
 * The kinds that rest holds after its header, with their rows, for which table
 * has room: as many kinds as it counts, and a row for each four bytes.
 */
static const char *
read_kinds(rest_t *rest, kinds_table_t *table)
{
	static const char *const cut = "the file ends inside a kind";
	smlm_operation_t *row = table->operations;
	const uint8_t *at;
	smlm_kind_t *kind;
	uint32_t count;

	for (uint32_t i = 0; i < table->count; i++) {
		kind = &table->kinds[i];
		at = part(rest, SMLM_IMAGE_KIND_TABLE_KIND_SIZE);
		if (at == NULL)
			return (cut);
		count = smlm_load_le(at +
		    SMLM_IMAGE_KIND_TABLE_KIND_OPERATION_COUNT_OFFSET,
		    SMLM_IMAGE_KIND_TABLE_KIND_OPERATION_COUNT_SIZE);
		/* An end policy is no part of what an image is judged by. */
		*kind = (smlm_kind_t){ .operations = row,
		    .operation_count = count, .end_count = 1 };
		memcpy(kind->identification,
		    at + SMLM_IMAGE_KIND_TABLE_KIND_IDENTIFICATION_OFFSET,
		    sizeof(kind->identification));
		for (uint32_t k = 0; k < count; k++) {
			at = part(rest, SMLM_IMAGE_KIND_TABLE_OPERATION_SIZE);
			if (at == NULL)
				return (cut);
			*row++ = (smlm_operation_t){
			    .arguments =
			    at[SMLM_IMAGE_KIND_TABLE_OPERATION_ARGUMENTS_OFFSET],
			    .results =
			    at[SMLM_IMAGE_KIND_TABLE_OPERATION_RESULTS_OFFSET],
			    .form = at[SMLM_IMAGE_KIND_TABLE_OPERATION_FORM_OFFSET],
			    .units =
			    at[SMLM_IMAGE_KIND_TABLE_OPERATION_UNITS_OFFSET] };
		}
	}
	return (rest->left == 0 ? NULL : "bytes follow the last kind");
}

const char *
kinds_read(const uint8_t *bytes, size_t size, kinds_table_t *out)
{
	rest_t rest = { .at = bytes, .left = size };
	const uint8_t *header = part(&rest, SMLM_IMAGE_KIND_TABLE_SIZE);
	const char *why = NULL;

	*out = (kinds_table_t){ .kinds = NULL };
	if (header == NULL ||
	    smlm_load_le(header + SMLM_IMAGE_KIND_TABLE_MAGIC_OFFSET,
	    SMLM_IMAGE_KIND_TABLE_MAGIC_SIZE) != SMLM_IMAGE_KINDS_MAGIC)
		return ("this is no table of kinds");
	out->count = smlm_load_le(header +
	    SMLM_IMAGE_KIND_TABLE_KIND_COUNT_OFFSET,
	    SMLM_IMAGE_KIND_TABLE_KIND_COUNT_SIZE);
	/* The count is held to the file before room is asked for it. */
	if (out->count > rest.left / SMLM_IMAGE_KIND_TABLE_KIND_SIZE) {
		out->count = 0;
		return ("the file counts more kinds than it holds");
	}
	out->kinds = calloc((size_t)out->count + 1, sizeof(*out->kinds));
	out->operations = calloc(rest.left / sizeof(*out->operations) + 1,
	    sizeof(*out->operations));
	if (out->kinds == NULL || out->operations == NULL)
		why = "out of memory";
	else
		why = read_kinds(&rest, out);
	if (why == NULL && !smlm_device_tables_whole(&(smlm_config_t){
	    .kinds = out->kinds, .kind_count = out->count }))
		why = "a kind breaks a bound of the instruction set, or stands twice";
	if (why != NULL)
		kinds_free(out);
	return (why);
}

void
kinds_free(kinds_table_t *table)
{
	free(table->kinds);
	free(table->operations);
	*table = (kinds_table_t){ .kinds = NULL };
}
