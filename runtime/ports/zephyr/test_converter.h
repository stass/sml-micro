/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The converter for a test with nothing wired: what it makes of the board's supply,
 * which it can reach inside the chip, a converter that does not get to its end, and
 * how long an interrupt as urgent as the radio's is kept out.  No name of Zephyr's
 * appears here.
 */

#ifndef SMLM_ZEPHYR_TEST_CONVERTER_H
#define	SMLM_ZEPHYR_TEST_CONVERTER_H

#include <stdbool.h>
#include <stdint.h>

/* The board's supply in millivolts, by a channel of its own with a wider scale. */
uint32_t	smlm_zephyr_supply_mv(void);

/* Off, no conversion ends; back on, the one that was made does. */
void		smlm_zephyr_converter_ends(bool on);

/* Takes everything out of the cache of the code. */
void		smlm_zephyr_cache_empty(void);

/*
 * A probe interrupts every so many sixteenths of a microsecond, until it is stopped,
 * which answers the longest that one came behind its time, in the same, and counts
 * them.
 */
void		smlm_zephyr_probe_start(uint32_t steps);
uint32_t	smlm_zephyr_probe_stop(uint32_t *count);

#endif /* !SMLM_ZEPHYR_TEST_CONVERTER_H */
