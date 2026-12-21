/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test firmware of the nRF54L15 port's run frame, one case per build
 * (SMLM_NRF54L15_CASE_<name>), each with the build identifier
 * SMLM_NRF54L15_BUILD.  Every case takes its one line from the runner
 * through the run frame, so a test runs only after a start line, and
 * then:
 *
 *   pass           writes one line of its own and passes;
 *   restart        resets itself, so its block never ends;
 *   early_reset    resets itself before every other ready line, by a mark
 *                  kept in memory startup neither copies nor clears, then
 *                  passes;
 *   watchdog       starts a watchdog and resets itself before its ready
 *                  line, unless the watchdog is running or its expiry
 *                  caused this boot, so the boot after reports a watchdog
 *                  running;
 *   fault          executes a permanently undefined instruction, so the
 *                  fault record names the instruction's address;
 *   fault_outside  moves the main stack pointer, and its limit, into a
 *                  buffer outside the main stack before the same
 *                  instruction, so the fault record says the frame is
 *                  missing;
 *   stack_limit    moves the stack into a buffer whose lowest bytes are a
 *                  guard below the stack's limit, and pushes until past
 *                  the guard; the limit faults first and the record says
 *                  the guard is intact.  Built with
 *                  SMLM_NRF54L15_SEED_NO_STACK_LIMIT, the limit register
 *                  is cleared instead, the pushes overwrite the guard, and
 *                  the test fails;
 *   trace_line     writes a trace record of the most bytes a line carries,
 *                  then one of a byte more, which the writer refuses with
 *                  nothing sent, and passes when both did as they should.
 */

#include <stdint.h>

#include "nrf54l15.h"
#include "smlm_run.h"

#ifndef SMLM_NRF54L15_BUILD
#error "SMLM_NRF54L15_BUILD names the build on the ready line"
#endif

#if defined(SMLM_NRF54L15_CASE_fault_outside)
/* A stack for the fault's frame, outside the main stack's range. */
[[gnu::aligned(8)]] static uint8_t smlm_nrf54l15_outside[256];
#endif

#if defined(SMLM_NRF54L15_CASE_early_reset)
/* The mark of a boot that reset itself early, kept across that reset. */
enum { SMLM_NRF54L15_EARLY_MARK = 0x6561726cu };
[[gnu::section(".noinit")]] static uint32_t smlm_nrf54l15_early_mark;
#endif

#if defined(SMLM_NRF54L15_CASE_watchdog)
/* Five seconds of the 32.768 kHz clock, well inside the run's deadline. */
enum { SMLM_NRF54L15_WATCHDOG_TICKS = 5 * 32768 };
#endif

#if defined(SMLM_NRF54L15_CASE_stack_limit)
extern uint32_t smlm_nrf54l15_stack_limit[];

enum {
	SMLM_NRF54L15_OVERRUN_BYTES = 512,
	SMLM_NRF54L15_GUARD_BYTES = 64,
	SMLM_NRF54L15_GUARD_BYTE = 0xa5,
};

/* The overrun's stack; its lowest GUARD_BYTES lie below its limit. */
[[gnu::aligned(8)]] static uint8_t
    smlm_nrf54l15_overrun[SMLM_NRF54L15_OVERRUN_BYTES];

static bool
guard_intact(void)
{
	for (int i = 0; i < SMLM_NRF54L15_GUARD_BYTES; i++)
		if (smlm_nrf54l15_overrun[i] != SMLM_NRF54L15_GUARD_BYTE)
			return (false);
	return (true);
}

static void
report_guard(void)
{
	(void)smlm_nrf54l15_write_out(guard_intact() ?
	    "stack guard intact" : "stack guard overwritten");
}

/*
 * Moves the stack into the overrun buffer with its limit above the guard
 * and lowers it 32 bytes at a time, storing a word at each step, until
 * it reaches the buffer's start.  The limit stops the first push below it, before it
 * writes; without a limit the pushes overwrite the guard and the stack
 * comes back.
 */
static void
overrun(void)
{
	uintptr_t limit = (uintptr_t)smlm_nrf54l15_overrun +
	    SMLM_NRF54L15_GUARD_BYTES;
	uintptr_t main_limit = (uintptr_t)smlm_nrf54l15_stack_limit;
	uintptr_t main_limit_set;

	__asm__ volatile ("mrs %0, msplim" : "=r"(main_limit_set));
	(void)smlm_nrf54l15_write_out(main_limit_set == main_limit ?
	    "stack limit set" : "stack limit not set");
#ifdef SMLM_NRF54L15_SEED_NO_STACK_LIMIT
	limit = 0;
#endif
	for (int i = 0; i < SMLM_NRF54L15_GUARD_BYTES; i++)
		smlm_nrf54l15_overrun[i] = SMLM_NRF54L15_GUARD_BYTE;
	__asm__ volatile (
	    "mov r4, sp\n\t"
	    "msr msplim, %[limit]\n\t"
	    "mov sp, %[top]\n"
	    "1:\n\t"
	    "sub sp, sp, #32\n\t"
	    "str %[top], [sp]\n\t"
	    "cmp sp, %[bottom]\n\t"
	    "bhi 1b\n\t"
	    "mov sp, r4\n\t"
	    "msr msplim, %[main_limit]"
	    :
	    : [limit] "r"(limit),
	      [top] "r"(smlm_nrf54l15_overrun + sizeof(smlm_nrf54l15_overrun)),
	      [bottom] "r"(smlm_nrf54l15_overrun),
	      [main_limit] "r"(main_limit)
	    : "r4", "cc", "memory");
}
#endif

void
smlm_nrf54l15_fault_lines(void)
{
#if defined(SMLM_NRF54L15_CASE_stack_limit)
	report_guard();
#endif
}

void
smlm_nrf54l15_main(void)
{
#if defined(SMLM_NRF54L15_CASE_early_reset)
	if (smlm_nrf54l15_early_mark != SMLM_NRF54L15_EARLY_MARK) {
		smlm_nrf54l15_early_mark = SMLM_NRF54L15_EARLY_MARK;
		smlm_nrf54l15_reset_now();
	}
	smlm_nrf54l15_early_mark = 0;
#elif defined(SMLM_NRF54L15_CASE_watchdog)
	smlm_nrf54l15_boot_t boot = smlm_nrf54l15_boot();

	if (!boot.watchdog_running && !boot.watchdog_reset) {
		smlm_nrf54l15_watchdog_start(SMLM_NRF54L15_WATCHDOG_TICKS);
		smlm_nrf54l15_reset_now();
	}
#endif

	smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);

#if defined(SMLM_NRF54L15_CASE_pass) || \
    defined(SMLM_NRF54L15_CASE_early_reset) || \
    defined(SMLM_NRF54L15_CASE_watchdog)
	(void)smlm_nrf54l15_write_out("pass");
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
#elif defined(SMLM_NRF54L15_CASE_restart)
	smlm_nrf54l15_reset_now();
#elif defined(SMLM_NRF54L15_CASE_fault)
	__asm__ volatile ("udf #0");
#elif defined(SMLM_NRF54L15_CASE_fault_outside)
	__asm__ volatile (
	    "msr msplim, %0\n\t"
	    "mov sp, %1\n\t"
	    "udf #0"
	    : : "r"(smlm_nrf54l15_outside),
	    "r"(smlm_nrf54l15_outside + sizeof(smlm_nrf54l15_outside)));
#elif defined(SMLM_NRF54L15_CASE_stack_limit)
	overrun();
	report_guard();
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 1);
#elif defined(SMLM_NRF54L15_CASE_trace_line)
	{
		static uint8_t record[SMLM_RUN_RECORD_BYTES + 1];
		bool longest, past;

		for (size_t i = 0; i < sizeof(record); i++)
			record[i] = (uint8_t)i;
		longest = smlm_nrf54l15_write_trace(record,
		    SMLM_RUN_RECORD_BYTES);
		past = smlm_nrf54l15_write_trace(record, sizeof(record));
		if (longest && !past)
			smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 1);
	}
#else
#error "no SMLM_NRF54L15_CASE_ for this build"
#endif
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 2);
}
