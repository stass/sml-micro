/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The run frame's firmware: startup's reset path, then the frame.  Its test
 * is that the cycle counter advances once the start line is in, which it
 * does only with the trace enable set; the debugger that loaded the image
 * turned that enable off as it exited.  A runner sees the ready line with
 * the load token, how the boot takes or refuses its line, and a whole result
 * block with its CRC-32.  The seeds build it with the receive's decisions
 * broken (receive.c): one acts on a line whose CRC-32 is wrong, one has no
 * time bound and completes a line that stops partway.  Another seed puts a
 * constant in the load token's place, as an image the runner did not write
 * would carry.  One never starts the clock, so its counter stands still and
 * no ready line may come.  The last is never run: its frame is larger than
 * the main stack, which its build refuses.
 */

#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"

void
smlm_alif_hp_firmware(void)
{
	smlm_alif_hp_run_t run;
	uint32_t since;
#ifdef SMLM_ALIF_HP_SEED_DEEP
	uint8_t deep[8 * 1024];

	__asm__ volatile ("" : : "r" (deep) : "memory");
#endif

#ifndef SMLM_ALIF_HP_SEED_NO_CLOCK
	smlm_alif_hp_clock_start(0);
#endif
#ifdef SMLM_ALIF_HP_SEED_TOKEN
	smlm_alif_hp_load_token = 0x5eed;
#endif
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	smlm_alif_hp_run_out(&run, "frame test ran");
	DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
	since = DWT->CYCCNT;
	__ISB();
	if (DWT->CYCCNT == since) {
		smlm_alif_hp_run_out(&run, "the cycle counter stands still");
		smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_FAILED, 0);
	}
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}
