/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The seed corpus of the admission fuzz target (hosted): every admission
 * vector, encoded in the target's input format (fuzz_admission.h) with one
 * schedule.  test_fuzz_admission runs these inputs in the gate, and
 * fuzz_admission_seeds writes them out for a fuzzing engine, so the corpus
 * the gate checks is the corpus an engine starts from.
 */

#ifndef SMLM_FUZZ_SEEDS_H
#define SMLM_FUZZ_SEEDS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "fuzz_admission.h"
#include "smlm_admission_vectors.h"

/*
 * The count of seeds: one for each vector without a shape section, then
 * one for each program of spec/isa with a shape table, then the calls on
 * devices.  The samples of spec/image's shape rules are test_admission's.
 */
#define	SMLM_FUZZ_DEVICE_SEEDS	4
#define	SMLM_FUZZ_SEED_COUNT \
	(sizeof(smlm_vectors) / sizeof(smlm_vectors[0]) + \
	    sizeof(smlm_shaped_programs) / sizeof(smlm_shaped_programs[0]) + \
	    SMLM_FUZZ_DEVICE_SEEDS)

/*
 * The vector of seed i, below SMLM_FUZZ_SEED_COUNT.  A call on a device has its
 * needs from the target.
 */
const smlm_vector_t *smlm_fuzz_seed_vector(size_t i);

/*
 * Vector v as an input of the target, in input, with its byte count in
 * *size; or false when its table, its shape section or its size is beyond
 * what the target takes.
 */
bool	smlm_fuzz_seed(const smlm_vector_t *v,
    uint8_t input[SMLM_FUZZ_MAX_INPUT], size_t *size);

#endif /* !SMLM_FUZZ_SEEDS_H */
