/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP core's memories as its firmware links them, given before
 * alif_hp_sections.ld, which places every section.  The core sees its
 * 256 KB of ITCM at address 0 and its 1 MB of DTCM at 0x2000_0000 (Alif's
 * E3 hardware reference manual, AHRM0007 v2.11: Table 9-1, the global
 * memory map, and 9.3.1); every other bus master sees the ITCM at
 * 0x5000_0000, the address a boot entry loads it through.  No other
 * memory is named, so the link places nothing in MRAM or in bulk SRAM.
 */

MEMORY
{
	ITCM (rx) : ORIGIN = 0x00000000, LENGTH = 256K
	DTCM (rw) : ORIGIN = 0x20000000, LENGTH = 1024K
}
