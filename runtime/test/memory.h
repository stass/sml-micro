/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The object memory of a test process whose code has a constant section:
 * a block of one fixed layout, small enough for a test and with a scratch
 * no smaller than the scratch the tests give their processes, and the
 * start map that admission writes for the section.  A test admits the
 * code with sections whose start map is this memory's, then opens the
 * memory for the admitted code and starts the process with it.  Code
 * without a constant section gets no object memory, so its process has
 * none, as a process of spec/isa whose program has no byte string has
 * none.  The memory is the process's alone and must outlive it.
 */

#ifndef SMLM_TEST_MEMORY_H
#define SMLM_TEST_MEMORY_H

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "object.h"

/* The words of the block, and the start map words of the largest section. */
#define	SMLM_MEMORY_BLOCK_WORDS		118
#define	SMLM_MEMORY_START_WORDS		8

/* The word offset of the first heap object, whose reference is 4 times it. */
#define	SMLM_MEMORY_HEAP_AT		1

typedef struct smlm_memory smlm_memory_t;

struct smlm_memory {
	smlm_objects_storage_t	 storage;
	/* The region state the heap's objects are created under. */
	smlm_regions_storage_t	 regions;
	/* NULL for code without a constant section. */
	smlm_objects_t		*objects;
	uint32_t		 starts[SMLM_MEMORY_START_WORDS];
	uint32_t		 block[SMLM_MEMORY_BLOCK_WORDS];
};

/*
 * Lends m's start map to sections that have a constant section; returns
 * false, lending nothing, for a section whose map is larger than m's.
 */
bool	smlm_memory_lend(smlm_memory_t *m, smlm_sections_t *sections);

/*
 * Makes m's object memory for code, admitted with sections that m lent its
 * start map to, or none when code has no constant section; false if the
 * object memory refuses the code.
 */
bool	smlm_memory_open(smlm_memory_t *m, const smlm_code_t *code);

/*
 * Creates in m's heap a byte string of count bytes, a copy of bytes, and
 * gives its reference word in *owner; false if it does not fit.  Before
 * the process starts, as a value the process was given.
 */
bool	smlm_memory_string(smlm_memory_t *m, const smlm_code_t *code,
	    const uint8_t *bytes, uint32_t count, uint32_t *owner);

#endif /* !SMLM_TEST_MEMORY_H */
