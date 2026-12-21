/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The run's frame of a test firmware: the one line a boot takes from its
 * runner, and what the boot does with it.
 *
 * The receive is armed before the ready line, into a buffer in .bss, which
 * startup clears, and is complete on its end event alone: the line's
 * length is fixed, so no flush, match or received count is needed.  The
 * line is untrusted: it is read by the run format's reader, which checks
 * its form and CRC-32, and gives the serial peer exactly two choices, to
 * reset the device or to start the one test this firmware links, under an
 * identifier that names the run and nothing else.  Nothing the line says
 * survives a reset: the identifier lives in .bss too.
 */

#include <stdbool.h>
#include <stdint.h>

#include "nrf.h"
#include "run_line.h"

#include "nrf54l15.h"

/* The runner's line, as the receive left it. */
static uint8_t smlm_nrf54l15_runner_line[SMLM_RUN_RUNNER_LINE_BYTES];

/* The start line's execution identifier, once this boot took one. */
static struct {
	bool		taken;
	uint64_t	execution;
} smlm_nrf54l15_run;

void
smlm_nrf54l15_wait_for_good(void)
{
	for (;;)
		__WFI();
}

void
smlm_nrf54l15_reset_now(void)
{
	smlm_nrf54l15_console_drain();
	NVIC_SystemReset();
}

/* Refuses the runner's line; the boot takes no other. */
[[noreturn]] static void
refuse(smlm_run_refusal_t why)
{
	(void)smlm_nrf54l15_write_refused(why);
	smlm_nrf54l15_wait_for_good();
}

void
smlm_nrf54l15_run_begin(uint32_t build)
{
	smlm_nrf54l15_boot_t boot = smlm_nrf54l15_boot();
	bool armed = smlm_nrf54l15_receive_arm(smlm_nrf54l15_runner_line,
	    sizeof(smlm_nrf54l15_runner_line));
	smlm_run_taken_t taken;

	(void)smlm_nrf54l15_write_ready(build, boot);
	if (!boot.hfxo_started)
		(void)smlm_nrf54l15_write_out("startup hfxo did not start");
	if (!boot.lfxo_started)
		(void)smlm_nrf54l15_write_out("startup lfxo did not start");
	if (!armed) {
		(void)smlm_nrf54l15_write_out("run receive not armed");
		smlm_nrf54l15_wait_for_good();
	}
	/* The runner's deadline, not the firmware, bounds this wait. */
	while (!smlm_nrf54l15_receive_done())
		;
	smlm_nrf54l15_receive_stop();

	taken = smlm_run_take(smlm_nrf54l15_runner_line);
#ifdef SMLM_NRF54L15_SEED_LINE_UNCHECKED
	taken.accepted |= taken.why == SMLM_RUN_REFUSAL_CHECKSUM;
#endif
	if (!taken.accepted)
		refuse(taken.why);
	if (taken.kind == SMLM_RUN_LINE_KIND_RESET) {
		(void)smlm_nrf54l15_write_ack(taken.value);
		smlm_nrf54l15_reset_now();
	}
	/* The reader takes no other kind; a table that grew one is refused. */
	if (taken.kind != SMLM_RUN_LINE_KIND_START)
		refuse(SMLM_RUN_REFUSAL_FORM);
	if (boot.watchdog_running)
		refuse(SMLM_RUN_REFUSAL_WATCHDOG);
	smlm_nrf54l15_run.execution = taken.value;
	smlm_nrf54l15_run.taken = true;
	(void)smlm_nrf54l15_write_begin(build, taken.value, boot.reset_reasons);
}

void
smlm_nrf54l15_run_end(smlm_run_result_t result, uint32_t status)
{
	if (smlm_nrf54l15_run.taken)
		(void)smlm_nrf54l15_write_end(smlm_nrf54l15_run.execution,
		    result, status);
	smlm_nrf54l15_wait_for_good();
}

bool
smlm_nrf54l15_run_execution(uint64_t *execution)
{
	*execution = smlm_nrf54l15_run.execution;
	return (smlm_nrf54l15_run.taken);
}

void
smlm_nrf54l15_watchdog_start(uint32_t ticks)
{
	NRF_WDT31_S->CRV = ticks << WDT_CRV_CRV_Pos;
	NRF_WDT31_S->CONFIG = (WDT_CONFIG_SLEEP_Run << WDT_CONFIG_SLEEP_Pos) |
	    (WDT_CONFIG_HALT_Run << WDT_CONFIG_HALT_Pos);
	NRF_WDT31_S->TASKS_START = 1;
}
