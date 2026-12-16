/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The modes every interpreter suite runs under (design section 9, "Block
 * fuel charging" and "Dispatch strategies", their tests): each of the three
 * dispatch strategies, with block fuel charging off and on.  A suite's
 * main() passes its cases to smlm_modes_main(), which runs them six times,
 * and its calls of the interpreter go through smlm_modes_interpret(), which
 * runs them under the strategy of the mode being run.  Block charging is
 * the suite's own: code admitted with advances runs with it on, so the
 * suite admits code with or without them as *block_charging says.
 */

#ifndef SMLM_MODES_H
#define SMLM_MODES_H

#include <stdbool.h>
#include <stddef.h>

#include "interp.h"
#include "unit.h"

/* The strategies, in the order the modes run them. */
extern const smlm_dispatch_t	smlm_modes_strategies[3];

/*
 * Runs cases, as smlm_unit_main() does, under each strategy with
 * *block_charging false and then true, and returns the first nonzero
 * status, else 0.
 */
int		smlm_modes_main(const smlm_unit_case_t cases[], size_t count,
    int argc, char *argv[], bool *block_charging);

/* The strategy of the mode being run. */
smlm_dispatch_t	smlm_modes_strategy(void);

/* smlm_interpret, under the strategy of the mode being run. */
smlm_call_t	smlm_modes_interpret(smlm_process_t *process,
    smlm_fuel_t quantum);

#endif /* !SMLM_MODES_H */
