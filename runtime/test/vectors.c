/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The generated headers define their arrays static, so this file holds a
 * copy of its own, byte for byte the copy of a test file that includes them:
 * a vector found here is the test file's vector.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "load.h"
#include "smlm_isa.h"
#include "vectors.h"

#define	COUNT(array)	(sizeof(array) / sizeof((array)[0]))

const smlm_vector_t *
smlm_vector_named(const char *name)
{
	size_t i;

	for (i = 0; i < COUNT(smlm_vectors); i++)
		if (strcmp(smlm_vectors[i].name, name) == 0)
			return (&smlm_vectors[i]);
	for (i = 0; i < COUNT(smlm_shaped_programs); i++)
		if (strcmp(smlm_shaped_programs[i].name, name) == 0)
			return (&smlm_shaped_programs[i]);
	for (i = 0; i < COUNT(smlm_message_vectors); i++)
		if (strcmp(smlm_message_vectors[i].name, name) == 0)
			return (&smlm_message_vectors[i]);
	fprintf(stderr, "no vector %s\n", name);
	exit(1);
}

const smlm_process_vector_t *
smlm_process_vector_named(const char *name)
{
	size_t i;

	for (i = 0; i < COUNT(smlm_process_vectors); i++)
		if (strcmp(smlm_process_vectors[i].name, name) == 0)
			return (&smlm_process_vectors[i]);
	fprintf(stderr, "no process vector %s\n", name);
	exit(1);
}

smlm_vector_t
smlm_vector_edited(const smlm_vector_t *v, uint8_t *code, size_t code_bytes,
    const smlm_vector_edit_t *edits, size_t count)
{
	smlm_vector_t copy;
	size_t i, units;
	uint32_t b;

	if (v->code_bytes > code_bytes) {
		fprintf(stderr, "%s is too long to copy\n", v->name);
		exit(1);
	}
	/* A vector with no code has no array: v->code is NULL. */
	if (v->code_bytes > 0)
		memcpy(code, v->code, v->code_bytes);
	units = v->code_bytes / SMLM_ISA_CODE_UNIT_BYTES;
	for (i = 0; i < count; i++) {
		if (edits[i].at >= units ||
		    smlm_code_unit_at(code, edits[i].at) != edits[i].was ||
		    edits[i].now >> 8 * SMLM_ISA_CODE_UNIT_BYTES != 0) {
			fprintf(stderr, "%s has no unit %u of %#x, or %#x is "
			    "no unit\n", v->name, edits[i].at, edits[i].was,
			    edits[i].now);
			exit(1);
		}
		/* Code units are little-endian, as smlm_code_unit_at reads. */
		for (b = 0; b < SMLM_ISA_CODE_UNIT_BYTES; b++)
			code[(size_t)edits[i].at * SMLM_ISA_CODE_UNIT_BYTES +
			    b] = (uint8_t)(edits[i].now >> 8 * b);
	}
	copy = *v;
	copy.code = code;
	return (copy);
}

smlm_vector_t
smlm_vector_yield_app(smlm_asm_t *p, uint32_t value)
{
	smlm_vector_t app = *smlm_process_vector_named("isa/yield/yield")->program;

	smlm_op_li(p, 0, value);
	smlm_op_yield(p);
	smlm_op_ret(p, 0, 1);
	app.code = p->bytes;
	app.code_bytes = smlm_asm_finish(p);
	return (app);
}
