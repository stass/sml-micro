/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's memory as the firmware links it, given before
 * nrf54l15_sections.ld, which places every section and checks each
 * placement.  RRAM from address 0 to its end at 0x17D000.  RAM from past
 * the key management unit's push area (its first 96 bytes) to 192 KB:
 * whether the upper 64 KB are the core's to use is not settled, and that
 * extent already leaves out the coprocessor's saved context in the top
 * 512 bytes.
 */

MEMORY
{
	RRAM (rx) : ORIGIN = 0x00000000, LENGTH = 0x17D000
	RAM (rw)  : ORIGIN = 0x20000060, LENGTH = 192K - 0x60
}
