/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The seed of the link check's flash rule: a stand-in for pico-sdk's
 * flash_range_erase, reached from PendSV so that the link keeps it.  The
 * check must refuse the firmware that links it.
 */

#include <stddef.h>
#include <stdint.h>

#include "rp2040.h"

void	flash_range_erase(uint32_t offset, size_t count);

[[gnu::noinline]] void
flash_range_erase(uint32_t offset, size_t count)
{
	smlm_rp2040_witness.value = offset + (uint32_t)count;
}

void
smlm_rp2040_pendsv(void)
{
	flash_range_erase(0, 0);
}
