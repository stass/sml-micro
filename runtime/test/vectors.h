/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test files' access to the generated vectors (hosted): a vector by
 * name, and a program of spec/isa with some of its code units changed, the
 * way the tests build an input that no specification case states.  A name
 * that names no vector, or an edit that does not find the unit it expects,
 * is a mistake in the test: it stops the test program with a message, so it
 * never turns into a test of something else.
 */

#ifndef SMLM_VECTORS_H
#define SMLM_VECTORS_H

#include <stddef.h>
#include <stdint.h>

#include "assembly.h"
#include "smlm_admission_vectors.h"
#include "smlm_process_vectors.h"

/* The program or image of spec/isa or spec/image of the name. */
const smlm_vector_t		*smlm_vector_named(const char *name);

/* The process of spec/isa of the name. */
const smlm_process_vector_t	*smlm_process_vector_named(const char *name);

/* A change of code unit at, which must hold was, to now, a code unit. */
typedef struct smlm_vector_edit smlm_vector_edit_t;

struct smlm_vector_edit {
	uint32_t	at;
	uint32_t	was;
	uint32_t	now;
};

/*
 * The program v with its code copied into code, which holds code_bytes,
 * and the count edits made to the copy in order.  The copy is the
 * program's code from then on: code must outlive the program returned.
 */
smlm_vector_t	smlm_vector_edited(const smlm_vector_t *v, uint8_t *code,
    size_t code_bytes, const smlm_vector_edit_t *edits, size_t count);

/*
 * The program of the process isa/yield/yield as an app, which may hold no
 * HALT: it yields once and returns value.  It is written into p, which
 * begins zeroed and whose bytes are the code of the program returned.
 */
smlm_vector_t	smlm_vector_yield_app(smlm_asm_t *p, uint32_t value);

#endif /* !SMLM_VECTORS_H */
