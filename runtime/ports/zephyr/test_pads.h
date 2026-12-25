/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The pads of the board for a test with nothing wired: a pad drives itself through
 * its own output, as a button or a part at its contact would.  No name of Zephyr's
 * appears here.
 */

#ifndef SMLM_ZEPHYR_TEST_PADS_H
#define	SMLM_ZEPHYR_TEST_PADS_H

#include <stdbool.h>
#include <stdint.h>

/*
 * wire puts a button to ground at a pad that is an input, let go, or a part that
 * drives both levels, high; unwire takes it off.  hold gives the level: a button
 * that is held high is let go, and its pad has what its pull makes.
 */
void	smlm_zephyr_pads_wire(uint32_t pin, bool part);
void	smlm_zephyr_pads_unwire(uint32_t pin);
void	smlm_zephyr_pads_hold(uint32_t pin, bool high);

/* The pad's own level, where its input is on, and whether it is driven. */
bool	smlm_zephyr_pads_high(uint32_t pin);
bool	smlm_zephyr_pads_driven(uint32_t pin);

/* Whether an interrupt is asked for at a level of the pad. */
bool	smlm_zephyr_pads_asked(uint32_t pin);

#endif /* !SMLM_ZEPHYR_TEST_PADS_H */
