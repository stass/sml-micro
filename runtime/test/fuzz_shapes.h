/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the shape section's admission and of the object
 * memory over the shapes it admits.  An input is a shape section: its
 * bytes, cut to SMLM_FUZZ_SHAPES_MAX_INPUT, copied into an allocation of
 * exactly their size and admitted with a fixed program of one function of
 * one HALT, whose code and table are allocations of their own.  When the
 * table is admitted, every shape is read back, the bitmap words of the
 * first SMLM_FUZZ_SHAPES_MAX_SLOTS slots of each, and one word past them,
 * are read for every ID up to one past the table, and one object
 * of each shape, of SMLM_FUZZ_SHAPES_COUNT elements where it has an
 * element description, is created in a small heap and resolved.  The seed
 * corpus is every shape vector of spec/image; test_fuzz_shapes runs it and
 * the committed findings (runtime/test/fuzz/shapes), and fuzz_shapes_seeds
 * writes it out for a fuzzing engine.
 */

#ifndef SMLM_FUZZ_SHAPES_H
#define SMLM_FUZZ_SHAPES_H

#include <stddef.h>
#include <stdint.h>

#include "admission.h"

#define	SMLM_FUZZ_SHAPES_MAX_INPUT	16384
#define	SMLM_FUZZ_SHAPES_MAX_SLOTS	64
#define	SMLM_FUZZ_SHAPES_COUNT		3

/*
 * Admits the input as above and aborts where admission or the object
 * memory breaks a promise the target checks (fuzz_shapes.c lists them).
 * Returns the outcome of admission, with the refusal in *refusal.
 */
smlm_admission_outcome_t smlm_fuzz_shapes(const uint8_t *data, size_t size,
    smlm_refusal_t *refusal);

/* The entry point of libFuzzer and compatible engines. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif
