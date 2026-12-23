/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a fuzzing engine calls for the sections of fuzz_tables.h, apart from
 * them so that another target can take its image from a frame of theirs.
 */

#include "fuzz_tables.h"

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_refusal_t refusal;

	(void)smlm_fuzz_tables(data, size, &refusal);
	return (0);
}
