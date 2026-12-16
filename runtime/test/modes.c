/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>

#include "interp.h"
#include "modes.h"
#include "unit.h"

const smlm_dispatch_t smlm_modes_strategies[3] = {
	SMLM_DISPATCH_SWITCH,
	SMLM_DISPATCH_GOTO,
	SMLM_DISPATCH_TAIL,
};

/* The strategy of the mode being run. */
static smlm_dispatch_t	strategy = SMLM_DISPATCH_SWITCH;

static const char *
strategy_name(smlm_dispatch_t d)
{
	switch (d) {
	case SMLM_DISPATCH_SWITCH:
		return ("switch");
	case SMLM_DISPATCH_GOTO:
		return ("goto");
	case SMLM_DISPATCH_TAIL:
		return ("tail");
	}
	return ("none");
}

int
smlm_modes_main(const smlm_unit_case_t cases[], size_t count, int argc,
    char *argv[], bool *block_charging)
{
	size_t i;
	int charging, first, status;

	first = 0;
	for (i = 0; i < sizeof(smlm_modes_strategies) /
	    sizeof(smlm_modes_strategies[0]); i++)
		for (charging = 0; charging < 2; charging++) {
			strategy = smlm_modes_strategies[i];
			*block_charging = charging == 1;
			printf("%s dispatch, block charging %s\n",
			    strategy_name(strategy), charging ? "on" : "off");
			status = smlm_unit_main(cases, count, argc, argv);
			if (first == 0)
				first = status;
		}
	return (first);
}

smlm_dispatch_t
smlm_modes_strategy(void)
{
	return (strategy);
}

smlm_call_t
smlm_modes_interpret(smlm_process_t *process, smlm_fuel_t quantum)
{
	return (smlm_interpret_by(strategy, process, quantum));
}
