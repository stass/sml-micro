/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A fault inside the run's block, provoked by the case the build names
 * (fault_cases.h), whose record is the run's result.  A fault that does not
 * come fails the run.
 */

#include "alif_hp_port.h"
#include "fault.h"
#include "fault_cases.h"

void
smlm_alif_hp_firmware(void)
{
	static smlm_alif_hp_run_t run;

	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	smlm_fault_provoke();
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_FAILED, 0);
}
