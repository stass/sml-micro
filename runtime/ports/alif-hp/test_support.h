/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the port's test firmwares share: lines of the result block that
 * carry a number, the end of a failed test, an engine with nothing loaded
 * to stop, the clock put just below a wrap of its counter, and a wait that
 * neither forms the time nor settles the timer.
 */

#ifndef SMLM_ALIF_HP_TEST_SUPPORT_H
#define SMLM_ALIF_HP_TEST_SUPPORT_H

#include <stdbool.h>
#include <stdint.h>

#include "alif_hp_port.h"

/*
 * How late a deadline may be seen: the timer's delta, the interrupt's entry
 * and the settling, with room for the test's own reads; 10 us.
 */
#define	SMLM_ALIF_HP_TEST_LATE	(SMLM_ALIF_HP_BUS_HZ / 100000u)

/*
 * The timer's delta, apart from the port's figure so that a test keeps its
 * bound over a port whose figure is seeded with a fault.
 */
#define	SMLM_ALIF_HP_TEST_DELTA	256u
static_assert(SMLM_ALIF_HP_DELTA_TICKS == SMLM_ALIF_HP_TEST_DELTA ||
    SMLM_ALIF_HP_DELTA_TICKS == 0, "the port's delta, or the seed's");

/* The lines "NAME HHHHHHHH" and "NAME HHHHHHHHHHHHHHHH". */
void	smlm_alif_hp_test_word(smlm_alif_hp_run_t *run, const char *name,
	    uint32_t word);
void	smlm_alif_hp_test_time(smlm_alif_hp_run_t *run, const char *name,
	    uint64_t time);

/* The line "WHAT HHHHHHHH", and the run ended as failed. */
[[noreturn]] void	smlm_alif_hp_test_fail(smlm_alif_hp_run_t *run,
			    const char *what, uint32_t value);

/* An engine of a configuration, in an arena the tests share. */
smlm_err	smlm_alif_hp_test_init(smlm_engine_t **out,
		    const smlm_config_t *config);

/* The one engine, made at the first call; ends the run if it is refused. */
smlm_engine_t	*smlm_alif_hp_test_engine(smlm_alif_hp_run_t *run);

/*
 * Whether a stop has been requested of the engine since its last run.  The
 * run this takes consumes it, and leaves an alarm the test armed as it is.
 */
bool	smlm_alif_hp_test_stopped(smlm_engine_t *engine);

/* The clock moved ahead to this many ticks before a wrap of its counter. */
void	smlm_alif_hp_test_near_wrap(uint32_t ahead);

/* Waits on the counter alone. */
void	smlm_alif_hp_test_wait(uint64_t ticks);

#endif /* SMLM_ALIF_HP_TEST_SUPPORT_H */
