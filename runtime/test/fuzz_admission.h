/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of admission.  An input of any length decodes to one
 * call of smlm_admit:
 *
 *   byte 0, bit 0   the role: set for a test, clear for an app
 *   byte 1          the byte count of the function table, capped at 32
 *   then            the function table: that many bytes, cut to those present
 *   then            the code section: every byte after the table
 *
 * A header byte the input does not have reads as zero, and an input is cut
 * to its first SMLM_FUZZ_MAX_INPUT bytes.  Each section is copied into an
 * allocation of exactly its size, and the scratch is one of its own, so a
 * read outside them is a sanitizer report.
 */

#ifndef SMLM_FUZZ_ADMISSION_H
#define SMLM_FUZZ_ADMISSION_H

#include <stddef.h>
#include <stdint.h>

#include "admission.h"

#define	SMLM_FUZZ_MAX_INPUT	4096
#define	SMLM_FUZZ_MAX_TABLE	32

/*
 * Admits the input as above and checks what admission promises of admitted
 * code: every instruction, walked from each function's entry by its length,
 * decodes and the walk ends at the function's end.  Aborts when it does
 * not.  Returns the outcome and fills *refusal when the input is refused.
 */
smlm_admission_outcome_t smlm_fuzz_admission(const uint8_t *data,
    size_t size, smlm_refusal_t *refusal);

/* The entry point of libFuzzer and compatible engines. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif
