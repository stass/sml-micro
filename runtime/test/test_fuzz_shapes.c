/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The shape fuzz target's corpus and findings: every shape vector and every
 * constant vector runs through the target clean, framed, with the vector's
 * verdict on its sections, and so does every committed finding.
 */

#include <dirent.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fuzz_shapes.h"
#include "smlm_admission_vectors.h"
#include "unit.h"

#define	COUNT(a)	(sizeof(a) / sizeof((a)[0]))

/*
 * Runs vector v, framed, through the target: a refused vector is refused
 * by the same rule at the same place, an admitted one admitted.
 */
static void
run_vector(smlm_unit_t *unit, const smlm_vector_t *v)
{
	static uint8_t input[SMLM_FUZZ_SHAPES_MAX_INPUT];
	smlm_admission_outcome_t outcome;
	smlm_refusal_t refusal;
	size_t size;

	size = smlm_fuzz_shapes_frame(input, sizeof(input), v->shapes,
	    v->shapes_bytes, v->constants, v->constants_bytes, v->root_maps,
	    v->root_maps_bytes);
	if (size == 0) {
		smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
		return;
	}
	outcome = smlm_fuzz_shapes(input, size, &refusal);
	if (v->verdict != SMLM_VECTOR_REFUSED ? outcome != SMLM_ADMITTED :
	    outcome != SMLM_REFUSED || refusal.kind != v->refusal.kind ||
	    (refusal.kind == SMLM_REFUSAL_SHAPE ?
	    refusal.shape.rule != v->refusal.shape.rule ||
	    refusal.shape.shape.raw != v->refusal.shape.shape.raw :
	    refusal.kind == SMLM_REFUSAL_ROOT_MAP ?
	    refusal.root_map.rule != v->refusal.root_map.rule ||
	    refusal.root_map.names_entry != v->refusal.root_map.names_entry ||
	    refusal.root_map.entry != v->refusal.root_map.entry :
	    refusal.constant.rule != v->refusal.constant.rule ||
	    refusal.constant.offset != v->refusal.constant.offset))
		smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
}

static void
test_corpus(smlm_unit_t *unit)
{
	for (size_t i = 0; i < COUNT(smlm_shape_vectors); i++)
		run_vector(unit, &smlm_shape_vectors[i]);
	for (size_t i = 0; i < COUNT(smlm_constant_vectors); i++)
		run_vector(unit, &smlm_constant_vectors[i]);
	for (size_t i = 0; i < COUNT(smlm_root_map_vectors); i++)
		run_vector(unit, &smlm_root_map_vectors[i]);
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
