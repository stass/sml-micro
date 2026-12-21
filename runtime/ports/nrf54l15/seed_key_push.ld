/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seed of the link's checks: the memory of nrf54l15.ld with RAM
 * starting at its first byte, so the first placement, the dma arena,
 * lies over the key management unit's push area.  nrf54l15_sections.ld
 * must refuse the link.
 */

MEMORY
{
	RRAM (rx) : ORIGIN = 0x00000000, LENGTH = 0x17D000
	RAM (rw)  : ORIGIN = 0x20000000, LENGTH = 192K
}
