/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test firmware of the console: a run whose block holds a line sent at
 * once and, after a quiet period in which nothing moves on the bus, a line
 * longer than one packet and the result.  Its witness counts the run's
 * steps, for a run whose console showed nothing.
 */

#include "rp2040.h"

enum {
	STARTED = 1,
	ENDED = 2,
};

/* The quiet period before the last lines. */
#define QUIET_US	3000000u

const uint32_t smlm_rp2040_run_deadline_us = SMLM_RP2040_RUN_DEADLINE_US;

void
smlm_rp2040_main(void)
{
	uint64_t from;

	smlm_rp2040_console_init();
	smlm_rp2040_run_begin(SMLM_RP2040_BUILD);
	smlm_rp2040_progress(STARTED);
	smlm_rp2040_run_out("started");
	from = smlm_rp2040_now_us();
	while (smlm_rp2040_now_us() - from < QUIET_US)
		smlm_rp2040_feed();
	smlm_rp2040_run_out("a line of more than one packet, sent on a bus that "
	    "was idle for three seconds before it");
	smlm_rp2040_run_end(SMLM_RUN_RESULT_PASSED, 0);
	smlm_rp2040_progress(ENDED);
}
