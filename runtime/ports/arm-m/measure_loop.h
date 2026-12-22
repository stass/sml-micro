/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter over the hand-assembled loop of three steps
 * (loop_program.h), called with no image and no app and measured in the
 * windows of measure.h.  loop_code is the program's bytes,
 * SMLM_MEASURE_LOOP_BYTES of them, where the link put them; the functions
 * take a copy of them at any address.
 *
 * loop measures one placement and one way of charging fuel: a window over
 * several calls, each a process started afresh and run to its HALT, which
 * is a sample spread over the program's SMLM_MEASURE_LOOP_DISPATCHES.  The
 * parts it is made of are here for a firmware that counts something else of
 * a call: admit; start, giving a process at the program's entry; and check,
 * which ends the run unless the call halted with the loop's sum.
 * loop_stacks writes how far the stack grew in the admissions and in loop's
 * calls so far.
 */

#ifndef SMLM_MEASURE_LOOP_H
#define SMLM_MEASURE_LOOP_H

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"

enum {
	SMLM_MEASURE_LOOP_BYTES = 22,
	SMLM_MEASURE_LOOP_DISPATCHES = 30004,
	SMLM_MEASURE_LOOP_CALLS = 5,
	SMLM_MEASURE_LOOP_FUEL = 1 << 30,
};

const uint8_t		*smlm_measure_loop_code(void);
const smlm_code_t	*smlm_measure_loop_admit(const uint8_t code[],
			    bool by_block);
smlm_process_t		*smlm_measure_loop_start(
			    const smlm_code_t *admitted);
void			smlm_measure_loop_check(smlm_call_t call);
void			smlm_measure_loop(const char *name,
			    const uint8_t code[], bool by_block);
void			smlm_measure_loop_stacks(void);

#endif /* SMLM_MEASURE_LOOP_H */
