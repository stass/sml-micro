/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The least libFuzzer binary, built at configure time of the fuzzing build
 * (runtime/CMakeLists.txt, SMLM_FUZZER): libFuzzer supplies main, so a
 * compiler without it fails to link this.
 */

#include <stddef.h>
#include <stdint.h>

int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	(void)data;
	(void)size;
	return (0);
}
