/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The shape fuzz target's corpus and findings (fuzz_shapes.h): every shape
 * vector of spec/image runs through the target clean, with the vector's
 * verdict on its shapes, and so does every committed finding.
 */

#include <dirent.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fuzz_shapes.h"
#include "smlm_admission_vectors.h"
#include "unit.h"

#define	SHAPE_VECTOR_COUNT \
	(sizeof(smlm_shape_vectors) / sizeof(smlm_shape_vectors[0]))

static void
test_corpus(smlm_unit_t *unit)
{
	const smlm_vector_t *v;
	smlm_refusal_t refusal;
	smlm_admission_outcome_t outcome;

	for (size_t i = 0; i < SHAPE_VECTOR_COUNT; i++) {
		v = &smlm_shape_vectors[i];
		outcome = smlm_fuzz_shapes(v->shapes, v->shapes_bytes,
		    &refusal);
		if (v->verdict == SMLM_VECTOR_REFUSED ?
		    outcome != SMLM_REFUSED ||
		    refusal.shape.rule != v->refusal.shape.rule ||
		    refusal.shape.shape.raw != v->refusal.shape.shape.raw :
		    outcome != SMLM_ADMITTED)
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
	}
}

static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[SMLM_FUZZ_SHAPES_MAX_INPUT];
	struct dirent *entry;
	smlm_refusal_t refusal;
	char path[1024];
	size_t size;
	FILE *file;
	DIR *dir;

	dir = opendir(SMLM_FUZZ_SHAPES_FINDINGS);
	if (dir == NULL)
		return;
	while ((entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.')
			continue;
		snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_SHAPES_FINDINGS, entry->d_name);
		file = fopen(path, "rb");
		SMLM_CHECK(unit, file != NULL);
		if (file == NULL)
			continue;
		size = fread(input, 1, sizeof(input), file);
		fclose(file);
		(void)smlm_fuzz_shapes(input, size, &refusal);
	}
	closedir(dir);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_corpus),
	SMLM_UNIT_CASE(test_findings_replay),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
