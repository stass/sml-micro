/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The write of the FPU's registers that disturbs the engine thread
 * (test_source.h), in a file of its own so that a seed's can stand in its place.
 */

#include <stdint.h>

#include "test_source.h"

/* Rounding toward zero, subnormals flushed, the default NaN. */
#define	OTHER_MODES	(0x3u << 22 | 0x1u << 24 | 0x1u << 25)

void
smlm_zephyr_write_registers(void)
{
	static const uint32_t others[32] = { [0 ... 31] = 0x7fa5a5a5u };

	__asm__ volatile (
	    "vldmia %0, {s0-s31}\n\t"
	    "vmsr fpscr, %1"
	    : : "r"(others), "r"(OTHER_MODES)
	    : "s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9",
	      "s10", "s11", "s12", "s13", "s14", "s15", "s16", "s17", "s18",
	      "s19", "s20", "s21", "s22", "s23", "s24", "s25", "s26", "s27",
	      "s28", "s29", "s30", "s31", "memory");
}
