/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Runs the processes of one image as a host program does and prints what they
 * did that another process can tell (app_record.h), for the comparison of a
 * compiled app with the evaluator:
 *
 *	app_runner IMAGE FUEL OPTIONS [PACE]
 *
 * FUEL is the grant of each run and OPTIONS the configuration's option bits,
 * both decimal.  PACE is the count of ticks that the clock moves on by at each
 * reading, 0 where it is absent; when no process can act before a time that one
 * waits for, the clock moves to it.  A reading that moves the clock is the line
 * "clock" and its value, and a timer that is served the line "fired", its
 * process's slot and generation, its token and the count of its due times that it
 * was served for.  A device that signals its process, whose watch then fires, is
 * the line "signaled", its process's slot and generation, its place among those
 * of the process and the watch's token.  Each act is a line, which starts with
 * the slot and the generation of the process that acted:
 *
 *	S G send process S G ANSWER
 *	S G send service N ANSWER
 *	S G receive BYTES
 *	S G tick TOKEN MISSED BYTES
 *	S G answer TOKEN BYTES
 *	S G signal TOKEN BYTES
 *	S G removed
 *	S G gave_up
 *	S G registered TOKEN TICKS
 *	S G expected WORD SERIAL TOKEN
 *	S G reply WORD SERIAL ANSWER
 *	S G watched DEVICE TOKEN
 *	S G canceled TOKEN
 *	S G instant TICKS
 *	S G slept
 *	S G whereis N none
 *	S G whereis N W S G
 *	S G returned
 *	S G faulted NAME
 *
 * WORD and SERIAL are the address of a reply target.  ANSWER is the bytes of the
 * message as the receiver's ring or the target has them; "full"
 * and the count of the bytes that found no room; closed; or too_large.  BYTES are
 * hexadecimal digits, a hyphen for none; a tick is a receive of a timer's message,
 * which stands for MISSED firings beyond the first, and a signal one of a
 * watch's; removed is a receive that found a canceled registration's place.
 * TICKS are the instant made, or when a timer that was registered is due.  W is the word a look-up writes before the
 * address, 1 when a process was found.
 * The last line is "quiet" when no process can act again, or "cut" when the
 * runs reached the most fuel that a program may take.  Exits as engine_start.h
 * states, 0 for both of these.
 */

#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "engine.h"
#include "engine_start.h"
#include "smlmicro.h"
#include "section_file.h"

/* The fuel after which a program counts as one that does not end. */
#define	FUEL_BOUND	50000000u

static void
print_reading(uint64_t now)
{
	static uint64_t last;

	if (now != last)
		printf("clock %" PRIu64 "\n", now);
	last = now;
}

static int
run(const section_file_t *file, uint32_t fuel, uint32_t options,
    runner_clock_t *clock)
{
	started_engine_t started;
	uint64_t spent = 0;
	smlm_result_t r;
	bool more;
	int status;

	clock->read = print_reading;
	status = engine_start(file, options, clock, &started);
	if (status != 0)
		return (status);
	do {
		more = engine_run_on(started.engine, clock, fuel, &r);
		spent += r.spent;
	} while (more && spent < FUEL_BOUND);
	free(started.memory);
	/* A grant below the cost of a step runs nothing. */
	if (r.spent == 0 && r.reason == SMLM_RUN_GRANT) {
		puts("a step costs more than FUEL");
		return (RUNNER_FAILED);
	}
	puts(more ? "cut" : "quiet");
	return (0);
}

int
main(int argc, char *argv[])
{
	return (engine_runner_main("app_runner", argc, argv, run));
}
