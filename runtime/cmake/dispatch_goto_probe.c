/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Whether the compiler builds the computed-goto dispatch strategy of
 * runtime/src/interp.c for the target: a table of label addresses in
 * read-only storage, indexed by a byte, and a goto through it.
 */

#include <stdint.h>

uint32_t	smlm_goto_probe(const uint8_t *code);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wgnu-label-as-value"

uint32_t
smlm_goto_probe(const uint8_t *code)
{
	static const void *const table[] = { &&add, &&stop };
	uint32_t sum;

	sum = 0;
	goto *table[(uint8_t)(*code & 1)];
add:
	sum += *code++;
	goto *table[(uint8_t)(*code & 1)];
stop:
	return (sum);
}

#pragma clang diagnostic pop
