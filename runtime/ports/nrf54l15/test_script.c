/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A firmware that replays the schedule the build links in, the file
 * SMLM_NRF54L15_SCHEDULE names (CMakeLists.txt), in the scripted
 * logical-time mode (scripted.h), after the runner's start line.  The
 * block carries the trace the engine writes and the mode's lines, and ends
 * passed when the mode followed the schedule, else failed with the mode's
 * status; the board suite compares the block's trace with smlm's of the same
 * schedule.
 */

#include <stddef.h>
#include <stdint.h>

#include "scripted.h"
#include "smlm_run.h"

#include "nrf54l15.h"

static const uint8_t schedule[] = {
#embed SMLM_NRF54L15_SCHEDULE
};

void
smlm_nrf54l15_fault_lines(void)
{
}

void
smlm_nrf54l15_main(void)
{
	int status;

	smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);
	status = smlm_scripted(schedule, sizeof(schedule));
	smlm_nrf54l15_run_end(status == SMLM_SCRIPTED_FOLLOWED ?
	    SMLM_RUN_RESULT_PASSED : SMLM_RUN_RESULT_FAILED, (uint32_t)status);
}
