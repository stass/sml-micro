/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the admission of the shape and constant sections and
 * the root-map table, of the verifier's check of the constants' references,
 * of the lookup of root maps and of the object memory over the shapes
 * admitted.  An input is a frame: two bytes, little endian, the byte count
 * of the shape section, two more, the byte count of the constant section,
 * then the shape section and the constant section, each cut to what
 * follows, then the root-map table, all of the rest.  The whole input
 * is cut to SMLM_FUZZ_SHAPES_MAX_INPUT; each section is copied into an
 * allocation of exactly its size and admitted with a fixed program of one
 * function of one HALT, whose code and table are allocations of their own,
 * and a start map of exactly the words admission asks for.  When the
 * sections are admitted, the code is verified, every shape is read back,
 * the bitmap words of the first SMLM_FUZZ_SHAPES_MAX_SLOTS slots of each,
 * and one word past them, are read for every ID up to one past the table,
 * and one object of each shape, of SMLM_FUZZ_SHAPES_COUNT elements where it
 * has an element description, is created in a small heap and resolved,
 * and every entry of the table is found by the lookup at its PC and
 * window.  The seed corpus is every shape, constant and root-map vector,
 * framed;
 * test_fuzz_shapes runs it and the committed findings, and
 * fuzz_shapes_seeds writes it out for a fuzzing engine.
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
 * Admits the input as above and aborts where admission, the verifier or
 * the object memory breaks a promise the target checks.  Returns the
 * outcome of admission, with the refusal in *refusal.
 */
smlm_admission_outcome_t smlm_fuzz_shapes(const uint8_t *data, size_t size,
    smlm_refusal_t *refusal);

/*
 * Writes the frame of a shape section, a constant section and a root-map
 * table into out, at most capacity bytes, and returns its size, or 0 when
 * it does not fit or a section's count does not fit in two bytes.
 */
size_t	smlm_fuzz_shapes_frame(uint8_t *out, size_t capacity,
    const uint8_t *shapes, size_t shapes_bytes, const uint8_t *constants,
    size_t constants_bytes, const uint8_t *root_maps, size_t root_maps_bytes);

/* The entry point of libFuzzer and compatible engines. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif
