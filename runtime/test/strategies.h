/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The runner of the interpreter suites under each dispatch strategy.  A
 * suite's main() passes smlm_strategies_main() two lists of cases: those that
 * interpret code under the strategy being run, which it runs under each of
 * support.h's, and those it runs once, under the first: cases that interpret
 * no code, seeded failures of the harness, and cases that run their code
 * under every strategy themselves.  A suite reads the strategy being run with
 * smlm_strategy() and calls the interpreter with smlm_watched_interpret()
 * under it.
 */

#ifndef SMLM_STRATEGIES_H
#define SMLM_STRATEGIES_H

#include <stddef.h>

#include "support.h"
#include "unit.h"

/*
 * Runs, as smlm_unit_main() does, each case of each_strategy under every
 * strategy and then each case of once; with names on the command line, the
 * cases of either list so named.  Returns the first nonzero status, else 0.
 */
int		smlm_strategies_main(const smlm_unit_case_t each_strategy[],
    size_t each_count, const smlm_unit_case_t once[], size_t once_count,
    int argc, char *argv[]);

/* The strategy being run: the first while the cases of once run. */
smlm_dispatch_t	smlm_strategy(void);

#endif /* !SMLM_STRATEGIES_H */
