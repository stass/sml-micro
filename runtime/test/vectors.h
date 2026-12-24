/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test files' access to the generated vectors (hosted): a vector by
 * name.  A name that names no vector is a mistake in the test: it stops the
 * test program with a message, so it never turns into a test of something
 * else.
 */

#ifndef SMLM_VECTORS_H
#define SMLM_VECTORS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "assembly.h"
#include "smlm_admission_vectors.h"
#include "smlm_process_vectors.h"

/* The program or image of spec/isa or spec/image of the name. */
const smlm_vector_t		*smlm_vector_named(const char *name);

/*
 * Whether p, which it finishes, is the code of the vector name: a test that
 * runs a vector with another operand shows so that its copy is the vector's.
 */
bool				 smlm_vector_is(const char *name,
				    smlm_asm_t *p);

/* The process of spec/isa of the name. */
const smlm_process_vector_t	*smlm_process_vector_named(const char *name);

/*
 * The program of the process isa/yield/yield as an app, which may hold no
 * HALT: it yields once and returns value.  It is written into p, which
 * begins zeroed and whose bytes are the code of the program returned.
 */
smlm_vector_t	smlm_vector_yield_app(smlm_asm_t *p, uint32_t value);

#endif /* !SMLM_VECTORS_H */
