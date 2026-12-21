/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The boot firmware of the nRF54L15 port, one case per build
 * (SMLM_NRF54L15_CASE_<name>).  Each writes its ready line, with the build
 * identifier SMLM_NRF54L15_BUILD, and then:
 *
 *   boot           reports a crystal that did not start, then waits;
 *   fault          executes a permanently undefined instruction, so the
 *                  fault record names the instruction's address;
 *   fault_outside  moves the main stack pointer, and its limit, into a
 *                  buffer outside the main stack before the same
 *                  instruction, so the fault record says the frame is
 *                  missing; with the frame check's range test seeded out
 *                  it reports an address instead.
 */

#include <stdint.h>

#include "nrf54l15.h"

#ifndef SMLM_NRF54L15_BUILD
#error "SMLM_NRF54L15_BUILD names the build on the ready line"
#endif

#if defined(SMLM_NRF54L15_CASE_fault_outside)
/* A stack for the fault's frame, outside the main stack's range. */
[[gnu::aligned(8)]] static uint8_t smlm_nrf54l15_outside[256];
#endif

void
smlm_nrf54l15_main(void)
{
	smlm_nrf54l15_boot_t boot = smlm_nrf54l15_boot();

	(void)smlm_nrf54l15_write_ready(SMLM_NRF54L15_BUILD, boot);
	if (!boot.hfxo_started)
		(void)smlm_nrf54l15_write_out("startup hfxo did not start");
	if (!boot.lfxo_started)
		(void)smlm_nrf54l15_write_out("startup lfxo did not start");

#if defined(SMLM_NRF54L15_CASE_fault)
	__asm__ volatile ("udf #0");
#elif defined(SMLM_NRF54L15_CASE_fault_outside)
	__asm__ volatile (
	    "msr msplim, %0\n\t"
	    "mov sp, %1\n\t"
	    "udf #0"
	    : : "r"(smlm_nrf54l15_outside),
	    "r"(smlm_nrf54l15_outside + sizeof(smlm_nrf54l15_outside)));
#elif !defined(SMLM_NRF54L15_CASE_boot)
#error "no SMLM_NRF54L15_CASE_ for this build"
#endif
	for (;;)
		__asm__ volatile ("wfi");
}
