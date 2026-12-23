/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The fuzz target of the admission of a schema section (fuzz_tables.h). */

#include "fuzz_tables.h"

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "schema_text.h"
#include "smlm_image.h"
#include "smlm_isa.h"

static void
require(bool holds, const char *what)
{
	if (!holds) {
		fprintf(stderr, "fuzz_tables: %s\n", what);
		abort();
	}
}

/*
 * The size bytes at from in memory of their own, so that a read or a write
 * past them is a sanitizer report.  malloc(0) may give NULL, which is a
 * section of no bytes.
 */
static uint8_t *
copy_of(const uint8_t *from, size_t size)
{
	uint8_t *p = malloc(size);

	require(p != NULL || size == 0, "out of memory");
	if (size > 0)
		memcpy(p, from, size);
	return (p);
}

/* The size at bytes, at most left, which it is taken from. */
static size_t
cut(const uint8_t *bytes, size_t *left)
{
	size_t size = (size_t)bytes[0] | (size_t)bytes[1] << 8;

	if (size > *left)
		size = *left;
	*left -= size;
	return (size);
}

smlm_admission_outcome_t
smlm_fuzz_tables_then(const uint8_t *data, size_t size,
    smlm_refusal_t *refusal, void (*then)(const smlm_code_t *code,
    void *context), void *context)
{
	static const uint8_t empty[SMLM_FUZZ_TABLES_HEAD];
	uint8_t quotas[SMLM_IMAGE_APP_QUOTA_SIZE] = { 0 };
	uint8_t table[4] = { 0 }, unit[SMLM_ISA_CODE_UNIT_BYTES] = { 0 };
	smlm_isa_word_field_info_t op = { .shift = 0 };
	const uint8_t *constants_at, *schemas_at, *shapes_at;
	uint8_t *constants, *schemas, *shapes;
	size_t constants_bytes, schemas_bytes, scratch_bytes, shapes_bytes;
	smlm_admission_outcome_t outcome;
	smlm_code_storage_t storage;
	const smlm_code_t *code;
	schema_fault_t fault;
	uint32_t *starts;
	void *scratch;

	if (size < SMLM_FUZZ_TABLES_HEAD) {
		data = empty;
		size = sizeof(empty);
	}
	schemas_bytes = size - SMLM_FUZZ_TABLES_HEAD;
	shapes_bytes = cut(data + 1, &schemas_bytes);
	constants_bytes = cut(data + 3, &schemas_bytes);
	shapes_at = data + SMLM_FUZZ_TABLES_HEAD;
	constants_at = shapes_at + shapes_bytes;
	schemas_at = constants_at + constants_bytes;
	shapes = copy_of(shapes_at, shapes_bytes);
	constants = copy_of(constants_at, constants_bytes);
	schemas = copy_of(schemas_at, schemas_bytes);

	/* The limit, and a function of one HALT. */
	quotas[SMLM_IMAGE_APP_QUOTA_MAX_MESSAGE_BYTES_OFFSET] =
	    (uint8_t)(data[0] + 1);
	quotas[SMLM_IMAGE_APP_QUOTA_MAX_MESSAGE_BYTES_OFFSET + 1] =
	    data[0] == UINT8_MAX;
	(void)smlm_isa_word_field_lookup(SMLM_ISA_WORD_FIELD_OP, &op);
	unit[op.shift / 8] = (uint8_t)(SMLM_ISA_OPCODE_HALT << op.shift % 8);
	starts = malloc(smlm_admission_start_words(constants_bytes) *
	    sizeof(*starts) + 1);
	scratch_bytes = smlm_admission_scratch_bytes(sizeof(unit),
	    schemas_bytes);
	scratch = malloc(scratch_bytes);
	require(starts != NULL && scratch != NULL, "out of memory");

	outcome = smlm_admit(SMLM_ISA_ROLE_TEST, &(smlm_sections_t){
	    .table = table, .table_bytes = sizeof(table),
	    .code = unit, .code_bytes = sizeof(unit),
	    .shapes = shapes, .shapes_bytes = shapes_bytes,
	    .constants = constants, .constants_bytes = constants_bytes,
	    .quotas = quotas, .quotas_bytes = sizeof(quotas),
	    .schemas = schemas, .schemas_bytes = schemas_bytes,
	    .starts = starts,
	    .start_words = smlm_admission_start_words(constants_bytes) },
	    scratch, scratch_bytes, &storage, &code, refusal);
	require(outcome == SMLM_ADMITTED || (outcome == SMLM_REFUSED &&
	    (refusal->kind == SMLM_REFUSAL_SHAPE ||
	    refusal->kind == SMLM_REFUSAL_CONSTANT ||
	    (refusal->kind == SMLM_REFUSAL_SCHEMA &&
	    refusal->schema.word <= schemas_bytes / SMLM_IMAGE_WORD_BYTES))),
	    "no verdict on the sections");
	require(schemas_bytes == 0 ||
	    memcmp(schemas, schemas_at, schemas_bytes) == 0,
	    "admission wrote the section");
	require(outcome != SMLM_ADMITTED ||
	    schema_text(schemas, schemas_bytes, NULL, &fault),
	    "an admitted section that smlm-inspect cannot read");

	free(scratch);
	if (outcome == SMLM_ADMITTED && then != NULL)
		then(code, context);
	free(starts);
	free(schemas);
	free(constants);
	free(shapes);
	return (outcome);
}

smlm_admission_outcome_t
smlm_fuzz_tables(const uint8_t *data, size_t size, smlm_refusal_t *refusal)
{
	return (smlm_fuzz_tables_then(data, size, refusal, NULL, NULL));
}
