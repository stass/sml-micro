/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A source that breaks a chokepoint, for its test: a driver that stores to its
 * device's ready flag itself, with no order behind what it published.  Nothing
 * compiles this file.
 */

void
sent(smlm_ready_t *ready)
{
	ready->signaled = 1;
}
