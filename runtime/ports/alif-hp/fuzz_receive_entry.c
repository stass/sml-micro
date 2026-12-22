/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The receive's fuzz target as libFuzzer's entry, for a fuzzing build. */

#include <stddef.h>
#include <stdint.h>

#include "fuzz_receive.h"

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	smlm_alif_hp_fuzz_receive(data, size);
	return (0);
}
