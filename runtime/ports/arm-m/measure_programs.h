/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Compiled programs on a board, with no engine and no app: each image, held
 * in the firmware as constant data, goes through the container reader,
 * admission and the verifier as a host runner's file does, then one process
 * runs from function 0 to its end, measured in the windows of measure.h.
 *
 * Each program is timed four ways, the figures and windows named
 * PROGRAM_CHARGING_QUANTUM: fuel charged at every step (step) or by block
 * (block); and calls of a turn's quantum, as the scheduler makes them
 * (turn), or of one quantum so large that only a yield ends one (whole).  A
 * sample is the cycles from before the first call to after the last, the
 * program's collections among them and the start of its process not, spread
 * over the steps the host counted.  The collections a run finished follow
 * (PROGRAM_CHARGING_collections); then, for the turn's quantum, what each
 * of the board's events counts over a run of its own.
 *
 * A run whose program does not return the word the host's returned, or whose
 * image is refused, ends as failed, before the figure is written.
 */

#ifndef SMLM_MEASURE_PROGRAMS_H
#define SMLM_MEASURE_PROGRAMS_H

#include <stddef.h>
#include <stdint.h>

/*
 * One program: its image, the word it returned on the host and the steps it
 * executed there.  The build generates the table.
 */
typedef struct smlm_measure_program {
	const char	*name;
	const uint8_t	*image;
	size_t		 bytes;
	uint32_t	 returned;
	uint32_t	 steps;
} smlm_measure_program_t;

extern const smlm_measure_program_t	smlm_measure_programs[];
extern const size_t			smlm_measure_program_count;

/*
 * The board's: the name of its event of this index, NULL past the last; the
 * event counted from zero; and its count since.
 */
const char	*smlm_measure_event_name(size_t event);
void		 smlm_measure_event_start(size_t event);
uint32_t	 smlm_measure_event_stop(void);

void		 smlm_measure_run_programs(void);

#endif /* SMLM_MEASURE_PROGRAMS_H */
