/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A firmware that replays the schedule the build links in, the file
 * SMLM_AN547_SCHEDULE names (CMakeLists.txt), in the scripted logical-time
 * mode (scripted.h), and ends with the mode's status.  script_check.rb
 * compares the trace it prints with smlm's of the same schedule.
 */

#include <stddef.h>
#include <stdint.h>

#include "an547.h"
#include "scripted.h"

static const uint8_t schedule[] = {
#embed SMLM_AN547_SCHEDULE
};

int
smlm_an547_main(void)
{
	return smlm_scripted(schedule, sizeof(schedule));
}
