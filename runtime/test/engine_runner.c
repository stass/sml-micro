/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Runs one image as a host program does, loaded with smlm_load(), started
 * and run by the engine, and prints what each process returned, which no
 * interface tells a host:
 *
 *	engine_runner IMAGE FUEL OPTIONS [PACE]
 *
 * FUEL is the grant of each run and OPTIONS the configuration's option bits,
 * both decimal; PACE is the count of ticks that each reading moves the clock on
 * by, 0 where it is absent.  Prints "returned" and each word in hexadecimal, or
 * "faulted" and the fault's number, as the private bench runner does, so a
 * test compares the two; exits 0 when the process ended, 2 when the image was
 * not loaded, with the error's number, and 4 for any other failure, among
 * them a run that spends nothing before the process has ended, since the next
 * would spend nothing either: an image without a class holds no process
 * class, so it loads as an app without a process and has nothing to run.
 */

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "engine.h"
#include "engine_start.h"
#include "smlm_isa.h"
#include "smlmicro.h"
#include "section_file.h"

/*
 * Runs the image to the end of its processes, and prints what they returned if
 * in_place, the way every build runs: several turns in a call where the engine
 * gives them.
 */
static int
run_way(const section_file_t *file, uint32_t fuel, uint32_t options,
    runner_clock_t *clock, bool in_place)
{
	const uint32_t *stack;
	started_engine_t started;
	smlm_result_t r;
	smlm_call_t end;
	uint32_t count;
	int status;

	status = engine_start(file, options, clock, &started);
	if (status != 0)
		return (status);
	smlm_engine_set_turns_in_place(started.engine, in_place);
	while (engine_run_on(started.engine, clock, fuel, &r))
		;
	count = smlm_engine_processes(started.engine, 0);
	if (count == 0 || r.reason == SMLM_RUN_GRANT) {
		printf("not run to its end: a run spent nothing: %s\n",
		    r.reason == SMLM_RUN_GRANT ? "a step costs more than FUEL" :
		    "the image has no process to start; build it with a "
		    "manifest that starts one");
		free(started.memory);
		return (RUNNER_FAILED);
	}
	for (uint32_t p = 0; p < count; p++) {
		if (!smlm_engine_ended(started.engine, 0, p, &end, &stack)) {
			printf("not ended: process %" PRIu32 "\n", p);
			free(started.memory);
			return (RUNNER_FAILED);
		}
		if (!in_place)
			continue;
		if (end.result == SMLM_ISA_RESULT_RETURNED) {
			fputs("returned", stdout);
			for (uint32_t i = 0; i < end.words; i++)
				printf(" %08" PRIx32, stack[i]);
			fputc('\n', stdout);
		} else
			printf("faulted %d\n", (int)end.fault);
	}
	free(started.memory);
	return (0);
}

/*
 * The build that a profile counts runs an image with a call for each turn too,
 * as a process beside another app has it, so that the profile weighs both ends
 * of a turn.
 */
static int
run(const section_file_t *file, uint32_t fuel, uint32_t options,
    runner_clock_t *clock)
{
#ifdef SMLM_RUNNER_PROFILED
	runner_clock_t first = *clock;
	int status = run_way(file, fuel, options, &first, false);

	if (status != 0)
		return (status);
#endif
	return (run_way(file, fuel, options, clock, true));
}

int
main(int argc, char *argv[])
{
	return (engine_runner_main("engine_runner", argc, argv, run));
}
