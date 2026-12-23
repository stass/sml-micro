/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the admission of a schema section, whose tables name
 * the shapes and the constants of their image.  An input is a frame: a byte
 * that is one less than the app's message limit, the bytes of the shape
 * section and of the constant section in two bytes each, least significant
 * first, and then the shape, the constant and the schema section.
 */

#ifndef SMLM_FUZZ_TABLES_H
#define SMLM_FUZZ_TABLES_H

#include <stddef.h>
#include <stdint.h>

#include "admission.h"

/* The bytes before the sections. */
#define	SMLM_FUZZ_TABLES_HEAD	5

/*
 * Admits the image of one function that holds the sections of a frame, each
 * in memory of its exact size, and aborts when admission writes one, gives
 * no verdict, refuses by a rule of another kind than the three sections', or
 * admits a section that the reader for people (schema_text.h) cannot read.
 * *refusal is set when the outcome is SMLM_REFUSED.
 */
smlm_admission_outcome_t smlm_fuzz_tables(const uint8_t *data, size_t size,
    smlm_refusal_t *refusal);

/* The same, and calls then with the code of an image that is admitted. */
smlm_admission_outcome_t smlm_fuzz_tables_then(const uint8_t *data,
    size_t size, smlm_refusal_t *refusal,
    void (*then)(const smlm_code_t *code, void *context), void *context);

/* What a fuzzing engine calls: the same, with the verdict dropped. */
int		LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif
