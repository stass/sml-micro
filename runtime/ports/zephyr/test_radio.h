/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a run on a firmware with a radio adds to its test.  The test begins
 * once the radio sends, and the radio must have gone on sending, at its rate,
 * until the test's end; then it is turned off.  A test that ends in less than
 * ten seconds is too short to have met many of the radio's events, and is run
 * again.  The interrupts that the radio raises behind its packets are counted:
 * that a receiver heard one is not shown.  Without SMLM_ZEPHYR_RADIO there is
 * nothing to wait for, and with SMLM_ZEPHYR_RADIO_WAITS the test itself waits
 * for the radio and looks at it.
 */

#ifndef SMLM_ZEPHYR_TEST_RADIO_H
#define	SMLM_ZEPHYR_TEST_RADIO_H

#include <stdbool.h>

#ifdef SMLM_ZEPHYR_RADIO
bool	smlm_zephyr_on_air(void);
bool	smlm_zephyr_too_short(void);
bool	smlm_zephyr_stayed_on_air(void);
void	smlm_zephyr_off_air(void);
#else
static inline bool
smlm_zephyr_on_air(void)
{
	return (true);
}

static inline bool
smlm_zephyr_too_short(void)
{
	return (false);
}

static inline bool
smlm_zephyr_stayed_on_air(void)
{
	return (true);
}

static inline void
smlm_zephyr_off_air(void)
{
}
#endif

#endif /* SMLM_ZEPHYR_TEST_RADIO_H */
