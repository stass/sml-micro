/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Zephyr port's test firmware, one case each by definition:
 *
 *   SMLM_ZEPHYR_CASE_APP    the firmware's threads and their priorities are
 *                           those of the list below, and then the linked test
 *   SMLM_ZEPHYR_CASE_TEST   the linked test alone, one that port_test.h names
 *   SMLM_ZEPHYR_CASE_FAULT  one of the faults of fault_cases.h
 *   SMLM_ZEPHYR_CASE_STACK  a recursion past the engine thread's stack
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_zephyr.h"
#include "smlm_zephyr_port.h"
#include "smlm_zephyr_run.h"
#include "test_radio.h"

#ifdef SMLM_ZEPHYR_CASE_APP
#include "port_test.h"
#include "test_source.h"
#define	SMLM_ZEPHYR_CASE_WRITES_VALUES

/* The threads of the firmware; main has ended unless it holds a radio. */
static const struct {
	const char	*name;
	int32_t		 priority;
} threads[] = {
	{ "idle", 15 },
	{ SMLM_ZEPHYR_THREAD, 14 },
	{ SMLM_ZEPHYR_TEST_THREAD, SMLM_ZEPHYR_TEST_PRIORITY },
#ifdef SMLM_ZEPHYR_RADIO
	{ "main", 0 },
	/* The controller's two, the host's three, and the kernel's work queue. */
	{ "BT CTLR RX pri", -10 },
	{ "BT CTLR RX", -8 },
	{ "BT RX WQ", -8 },
	{ "bt_tx_processor", -1 },
	{ "sysworkq", -1 },
	{ "BT LW WQ", 10 },
#endif
};

enum { THREADS = sizeof(threads) / sizeof(threads[0]) };

static bool
same(const char *a, const char *b)
{
	while (*a != '\0' && *a == *b) {
		a++;
		b++;
	}
	return (*a == *b);
}

/* How many threads were seen, and how many of them the list has. */
struct count {
	uint32_t	seen;
	uint32_t	listed;
};

static void
see(const char *name, int32_t priority, void *context)
{
	struct count *count = context;
	uint32_t before = count->listed;

	count->seen++;
	for (size_t i = 0; i < THREADS; i++)
		if (same(name, threads[i].name) &&
		    priority == threads[i].priority)
			count->listed++;
	smlm_port_test_value("thread", name, (uint32_t)priority);
	if (count->listed == before)
		smlm_port_test_fail("thread not in the list", name,
		    (uint32_t)priority);
}

static bool
test_threads(void)
{
	struct count count = { 0 };

	smlm_zephyr_threads(see, &count);
	if (count.seen != THREADS || count.listed != THREADS)
		return (smlm_port_test_fail("threads", "seen", count.seen));
	return (true);
}

static bool
run_case(void)
{
	return (smlm_port_test_report("threads", test_threads()) &&
	    smlm_port_test_run());
}
#endif

#ifdef SMLM_ZEPHYR_CASE_TEST
#include "port_test.h"
#include "test_source.h"
#define	SMLM_ZEPHYR_CASE_WRITES_VALUES

static bool
run_case(void)
{
	return (smlm_port_test_run());
}
#endif

#ifdef SMLM_ZEPHYR_CASE_FAULT
#include "fault.h"
#include "fault_cases.h"

void
smlm_fault_say(const char *text)
{
	smlm_zephyr_run_say(text);
}

static bool
run_case(void)
{
	smlm_fault_provoke();
	return (false);
}
#endif

#ifdef SMLM_ZEPHYR_CASE_STACK
/* Volatile, so that each call keeps its frame. */
static uint32_t
deeper(volatile uint32_t *above)
{
	volatile uint32_t frame[16];

	frame[0] = *above + 1;
	return (frame[0] == 0 ? 0 : deeper(frame) + frame[0]);
}

static bool
run_case(void)
{
	volatile uint32_t start = 0;

	return (deeper(&start) == 0);
}
#endif

void
smlm_zephyr_main(void)
{
	bool passed;

	smlm_zephyr_run_begin(SMLM_ZEPHYR_BUILD);
#ifdef SMLM_ZEPHYR_RADIO_WAITS
	passed = run_case();
#else
	/* Again and again beside a radio, whose events are far apart. */
	passed = smlm_zephyr_on_air();
	do {
		passed = passed && run_case();
		smlm_zephyr_quiesce();
	} while (passed && smlm_zephyr_too_short());
	passed = passed && smlm_zephyr_stayed_on_air();
#endif
#ifdef SMLM_ZEPHYR_CASE_WRITES_VALUES
	smlm_port_test_value("stack", "deepest",
	    smlm_zephyr_stack_deepest());
#endif
	smlm_zephyr_off_air();
	smlm_zephyr_run_end(passed ? SMLM_RUN_RESULT_PASSED :
	    SMLM_RUN_RESULT_FAILED, 0);
}
