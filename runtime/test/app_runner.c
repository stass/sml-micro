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
 *	app_runner IMAGE FUEL OPTIONS
 *
 * FUEL is the grant of each run and OPTIONS the configuration's option bits,
 * both decimal.  Each act is a line, which starts with the slot and the
 * generation of the process that acted:
 *
 *	S G send process S G ANSWER
 *	S G send service N ANSWER
 *	S G receive BYTES
 *	S G whereis N none
 *	S G whereis N W S G
 *	S G returned
 *	S G faulted NAME
 *
 * ANSWER is the bytes of the message as the receiver's ring has them; "full"
 * and the count of the bytes that found no room; closed; or too_large.  BYTES are hexadecimal digits, a hyphen for none; W is
 * the word a look-up writes before the address, 1 when a process was found.
 * The last line is "quiet" when no process can act again, or "cut" when the
 * runs reached the most fuel that a program may take.  Exits as engine_start.h
 * states, 0 for both of these.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "engine.h"
#include "engine_start.h"
#include "smlmicro.h"
#include "section_file.h"

/* The fuel after which a program counts as one that does not end. */
#define	FUEL_BOUND	50000000u

static int
run(const section_file_t *file, uint32_t fuel, uint32_t options)
{
	started_engine_t started;
	uint64_t spent = 0;
	smlm_result_t r;
	int status;

	status = engine_start(file, options, &started);
	if (status != 0)
		return (status);
	do {
		r = smlm_run(started.engine, fuel, SMLM_NEVER);
		spent += r.spent;
	} while (r.spent != 0 && spent < FUEL_BOUND);
	free(started.memory);
	/* A grant below the cost of a step runs nothing. */
	if (r.spent == 0 && r.reason == SMLM_RUN_GRANT) {
		puts("a step costs more than FUEL");
		return (RUNNER_FAILED);
	}
	puts(r.spent == 0 ? "quiet" : "cut");
	return (0);
}

int
main(int argc, char *argv[])
{
	return (engine_runner_main("app_runner", argc, argv, run));
}
