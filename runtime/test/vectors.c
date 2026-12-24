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

bool
smlm_vector_is(const char *name, smlm_asm_t *p)
{
	const smlm_vector_t *v = smlm_vector_named(name);

	return (smlm_asm_finish(p) == v->code_bytes &&
	    memcmp(p->bytes, v->code, v->code_bytes) == 0);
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
