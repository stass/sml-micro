/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The range check of every EasyDMA transfer the port arms: EasyDMA reaches
 * RAM alone, and a transfer pointed elsewhere can fault or corrupt RAM, so
 * no transfer is armed unless its whole range lies in the linked RAM.
 * Pure, so the check runs before any register is written, and the host
 * tests it at RAM's bounds.
 */

#ifndef SMLM_NRF54L15_DMA_H
#define	SMLM_NRF54L15_DMA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/*
 * Whether the bytes [address, address + bytes) lie wholly within
 * [ram_start, ram_end).  An empty range is refused: no transfer of nothing
 * is ever armed.  No sum is formed, so no range wraps past the address
 * space's end.
 */
static inline bool
smlm_nrf54l15_dma_range_ok(uintptr_t address, size_t bytes,
    uintptr_t ram_start, uintptr_t ram_end)
{
#ifdef SMLM_NRF54L15_SEED_DMA_END
	/* Seeded fault: the end bound one byte too far. */
	return (bytes != 0 && address >= ram_start && address < ram_end &&
	    bytes <= ram_end - address + 1);
#else
	return (bytes != 0 && address >= ram_start && address < ram_end &&
	    bytes <= ram_end - address);
#endif
}

#endif
