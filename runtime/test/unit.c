/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "unit.h"

struct smlm_unit {
	const char	*case_name;
	bool		 failed;
};

static const smlm_unit_case_t	*find_case(const smlm_unit_case_t cases[],
    size_t count, const char *name);
static bool			 run_case(const smlm_unit_case_t *c);

void
smlm_unit_fail(smlm_unit_t *unit, const char *file, int line,
    const char *expr)
{
	unit->failed = true;
	printf("FAIL %s: %s:%d: %s\n", unit->case_name, file, line, expr);
}

void
smlm_unit_fail_eq(smlm_unit_t *unit, const char *file, int line,
    const char *expr, intmax_t got, intmax_t want)
{
	unit->failed = true;
	printf("FAIL %s: %s:%d: %s is %jd, expected %jd\n", unit->case_name,
	    file, line, expr, got, want);
}

bool
smlm_unit_failed(const smlm_unit_t *unit)
{
	return (unit->failed);
}

void *
smlm_unit_alloc(size_t bytes)
{
	void *p;

	p = calloc(1, bytes == 0 ? 1 : bytes);
	if (p == NULL) {
		fprintf(stderr, "out of memory for %zu bytes\n", bytes);
		exit(1);
	}
	return (p);
}

int
smlm_unit_main(const smlm_unit_case_t cases[], size_t count, int argc,
    char *argv[])
{
	const smlm_unit_case_t *c;
	bool all_passed;

	/*
	 * Line by line, so a sanitizer that ends the process loses no
	 * report: a failed case leaves its storage behind, and on Linux
	 * LeakSanitizer then exits without flushing the output.
	 */
	setvbuf(stdout, NULL, _IOLBF, BUFSIZ);
	all_passed = true;
	if (argc <= 1) {
		for (size_t i = 0; i < count; i++)
			all_passed = run_case(&cases[i]) && all_passed;
		return (all_passed ? 0 : 1);
	}
	for (int i = 1; i < argc; i++) {
		c = find_case(cases, count, argv[i]);
		if (c == NULL) {
			fprintf(stderr, "%s: no case named %s\n", argv[0],
			    argv[i]);
			return (2);
		}
		all_passed = run_case(c) && all_passed;
	}
	return (all_passed ? 0 : 1);
}

static const smlm_unit_case_t *
find_case(const smlm_unit_case_t cases[], size_t count, const char *name)
{
	for (size_t i = 0; i < count; i++) {
		if (strcmp(cases[i].name, name) == 0)
			return (&cases[i]);
	}
	return (NULL);
}

static bool
run_case(const smlm_unit_case_t *c)
{
	smlm_unit_t unit = { .case_name = c->name, .failed = false };

	c->run(&unit);
	if (!unit.failed)
		printf("ok %s\n", c->name);
	return (!unit.failed);
}
