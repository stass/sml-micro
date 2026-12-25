/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The runtime's unit-test runner (hosted).
 *
 * A test file defines its cases as static functions, lists them in one
 * table and passes it to smlm_unit_main() from main().  A case left out of
 * the table is an unused static function, which the warning set rejects.
 * A failed check reports the case, file, line and expression, and returns
 * from the function it is written in; so checks belong in the case function
 * itself, not in helpers it calls.
 */

#ifndef SMLM_UNIT_H
#define SMLM_UNIT_H

#include <stddef.h>
#include <stdint.h>

/* The state of the case that is running. */
typedef struct smlm_unit smlm_unit_t;

typedef struct smlm_unit_case smlm_unit_case_t;

struct smlm_unit_case {
	const char	*name;
	void		(*run)(smlm_unit_t *unit);
};

#define SMLM_UNIT_CASE(fn)	{ #fn, fn }

/* Ends the case if cond is false. */
#define SMLM_CHECK(unit, cond) do {					\
	if (!(cond)) {							\
		smlm_unit_fail((unit), __FILE__, __LINE__, #cond);	\
		return;							\
	}								\
} while (0)

/*
 * Ends the case unless the integers got and want are equal, compared and
 * printed as intmax_t: an unsigned value above INTMAX_MAX needs another check.
 */
#define SMLM_CHECK_EQ(unit, got, want) do {				\
	intmax_t got_value = (got);					\
	intmax_t want_value = (want);					\
									\
	if (got_value != want_value) {					\
		smlm_unit_fail_eq((unit), __FILE__, __LINE__, #got,	\
		    got_value, want_value);				\
		return;							\
	}								\
} while (0)

void	smlm_unit_fail(smlm_unit_t *unit, const char *file, int line,
    const char *expr);
void	smlm_unit_fail_eq(smlm_unit_t *unit, const char *file, int line,
    const char *expr, intmax_t got, intmax_t want);

/* Whether a check of the running case failed: a long case ends there. */
bool	smlm_unit_failed(const smlm_unit_t *unit);

/*
 * A zeroed allocation of exactly bytes, or of one byte for none, so that an
 * access past what a test asked for is a sanitizer report.  When memory
 * runs out the test program stops with a message.  free() releases it.
 */
void	*smlm_unit_alloc(size_t bytes);

/*
 * Runs the cases named on the command line, or all of them, and returns the
 * process exit status: 0 when every case passed, 1 when one failed, 2 when
 * the command line names no such case.
 */
int	smlm_unit_main(const smlm_unit_case_t cases[], size_t count, int argc,
    char *argv[]);

#endif
