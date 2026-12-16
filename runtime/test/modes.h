/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The runner of the interpreter suites (design section 9, "Block fuel
 * charging" and "Dispatch strategies", their tests).  A suite's main()
 * passes smlm_modes_main() two lists of cases: those that interpret code in
 * the mode being run, which it runs in each of the six modes of support.h,
 * and those it runs once, in the first mode: cases that interpret no code,
 * seeded failures of the harness, and cases that run their code in every
 * mode themselves.  A suite reads the mode being run with smlm_mode(): it
 * admits code with advances when the mode has block charging on, and calls
 * the interpreter with smlm_watched_interpret() in that mode.
 */

#ifndef SMLM_MODES_H
#define SMLM_MODES_H

#include <stddef.h>

#include "support.h"
#include "unit.h"

/*
 * Runs, as smlm_unit_main() does, each case of each_mode in every mode and
 * then each case of once; with names on the command line, the cases of
 * either list so named.  Returns the first nonzero status, else 0.
 */
int		smlm_modes_main(const smlm_unit_case_t each_mode[],
    size_t each_count, const smlm_unit_case_t once[], size_t once_count,
    int argc, char *argv[]);

/* The mode being run: the first while the cases of once run. */
smlm_mode_t	smlm_mode(void);

#endif /* !SMLM_MODES_H */
