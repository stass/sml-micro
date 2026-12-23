/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the reader of the schema section
 * (tools/smlm-inspect/schema_text.h).  An input is a section: its bytes, cut
 * to SMLM_FUZZ_SCHEMAS_MAX_INPUT, in an allocation of exactly their size.
 * The target aborts where the reader breaks a promise: a refusal states what
 * is wrong at a word of the section, and a second read, which writes
 * the text, gives the same answer.
 */

#ifndef SMLM_FUZZ_SCHEMAS_H
#define SMLM_FUZZ_SCHEMAS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define	SMLM_FUZZ_SCHEMAS_MAX_INPUT	4096

/* Reads the input as above; returns whether it is a section. */
bool	smlm_fuzz_schemas(const uint8_t *data, size_t size);

/* The entry point of libFuzzer and compatible engines. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif
