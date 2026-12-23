/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The start of an engine over one image, shared by the runners that run a
 * compiled program as a host does (engine_runner.c, app_runner.c): arenas of
 * the image's own demand, a clock in logical time, one load and the start.
 */

#ifndef SMLM_ENGINE_START_H
#define SMLM_ENGINE_START_H

#include <stdint.h>

#include "engine.h"
#include "section_file.h"

/* The statuses a runner exits with, beside 0. */
#define	RUNNER_REFUSED	2
#define	RUNNER_FAILED	4

/*
 * A runner's clock, in logical time: each reading moves it on by pace ticks and
 * is given to read, where there is one, and engine_run_on() moves it to the next
 * time that a process waits for.
 */
typedef struct runner_clock runner_clock_t;
struct runner_clock {
	uint64_t	now;
	uint32_t	pace;
	void		(*read)(uint64_t now);
};

typedef struct started_engine started_engine_t;
struct started_engine {
	smlm_engine_t	*engine;
	void		*memory;	/* the caller's to free */
};

/*
 * Starts *out on the image of file with the option bits options and the clock
 * *clock, which lives as long as the engine.  Returns 0;
 * RUNNER_REFUSED for an image that is not loaded, with the error's number
 * printed on standard output; or RUNNER_FAILED.  Anything but 0 leaves
 * nothing to free.
 */
int	engine_start(const section_file_t *file, uint32_t options,
    runner_clock_t *clock, started_engine_t *out);

/*
 * Runs the engine on clock with one grant of fuel.  Returns whether another run
 * can do more: this one spent fuel, or nothing can run before a time that the
 * clock has now been moved to.
 */
bool	engine_run_on(smlm_engine_t *engine, runner_clock_t *clock,
    uint32_t fuel, smlm_result_t *r);

/*
 * The main function of a runner whose arguments are IMAGE FUEL OPTIONS and, if
 * the clock is to move, PACE: reads the image and gives it to run with the fuel
 * of a grant, above zero, the option bits and a clock.  Returns what run did, or RUNNER_FAILED.
 */
int	engine_runner_main(const char *tool, int argc, char *argv[],
    int (*run)(const section_file_t *file, uint32_t fuel, uint32_t options,
    runner_clock_t *clock));

#endif /* !SMLM_ENGINE_START_H */
