/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The verifier against its oracle: every program of spec/isa that
 * admission admits, with and without a shape table, gives here the
 * verifier's verdict that spec/isa derives (`verified`, or the first
 * `verifier_breach` by function, then PC), which tools/gen/vectors.rb
 * writes into smlm_admission_vectors.h.  The forbidden samples of
 * allocation_exceeds_reservation (spec/isa cases/allocation.dl and
 * samples.rb) are among them.
 *
 * The scratch the verifier is lent is an exact allocation with every bit
 * set, so a map the verifier did not clear marks every unit an edge target
 * and refuses every allocation, and an access past it is a sanitizer
 * report.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "least_quotas.h"
#include "smlm_admission_vectors.h"
#include "unit.h"
#include "units.h"
#include "vectors.h"
#include "verifier.h"

#define	VECTOR_COUNT	(sizeof(smlm_vectors) / sizeof(smlm_vectors[0]))
#define	SHAPED_PROGRAM_COUNT \
	(sizeof(smlm_shaped_programs) / sizeof(smlm_shaped_programs[0]))
#define	MESSAGE_VECTOR_COUNT						\
    (sizeof(smlm_message_vectors) / sizeof(smlm_message_vectors[0]))
#define	CONSTANT_VECTOR_COUNT \
	(sizeof(smlm_constant_vectors) / sizeof(smlm_constant_vectors[0]))

/*
 * The verdict of the verifier on the admitted program v, with scratch of
 * scratch_bytes, or of exactly what it asks for when scratch_bytes is
 * SIZE_MAX.  Returns false when admission does not admit v.  The sections
 * are copies the admitted code borrows until the verdict is given.
 */
static bool
verify_vector(const smlm_vector_t *v, size_t scratch_bytes,
    smlm_verifier_outcome_t *outcome, smlm_breach_t *breach)
{
	smlm_code_storage_t storage;
	smlm_refusal_t refusal;
	smlm_sections_t sections;
	const smlm_code_t *code;
	uint8_t *code_copy, *constants_copy, *map, *scratch, *shapes_copy;
	uint8_t *table_copy;
	uint32_t *starts;
	size_t map_bytes, start_words;
	bool admitted;

	table_copy = smlm_unit_alloc(v->table_bytes);
	code_copy = smlm_unit_alloc(v->code_bytes);
	shapes_copy = smlm_unit_alloc(v->shapes_bytes);
	constants_copy = smlm_unit_alloc(v->constants_bytes);
	start_words = smlm_admission_start_words(v->constants_bytes);
	starts = smlm_unit_alloc(start_words * sizeof(*starts));
	if (v->table_bytes > 0)
		memcpy(table_copy, v->table, v->table_bytes);
	if (v->code_bytes > 0)
		memcpy(code_copy, v->code, v->code_bytes);
	if (v->shapes_bytes > 0)
		memcpy(shapes_copy, v->shapes, v->shapes_bytes);
	if (v->constants_bytes > 0)
		memcpy(constants_copy, v->constants, v->constants_bytes);
	sections = (smlm_sections_t){
	    .quotas = smlm_least_quotas,
	    .quotas_bytes = sizeof(smlm_least_quotas),
	    .table = table_copy,
	    .code = code_copy, .shapes = shapes_copy,
	    .table_bytes = v->table_bytes, .code_bytes = v->code_bytes,
	    .shapes_bytes = v->shapes_bytes, .constants = constants_copy,
	    .constants_bytes = v->constants_bytes, .starts = starts,
	    .start_words = start_words, .schemas = v->schemas,
	    .schemas_bytes = v->schemas_bytes };
	map_bytes = smlm_admission_scratch_bytes(v->code_bytes,
	    v->schemas_bytes);
	map = smlm_unit_alloc(map_bytes);
	admitted = smlm_admit(v->role, &sections, map, map_bytes, &storage,
	    &code, &refusal) == SMLM_ADMITTED;
	free(map);
	if (admitted) {
		if (scratch_bytes == SIZE_MAX)
			scratch_bytes = smlm_verifier_scratch_bytes(code);
		scratch = smlm_unit_alloc(scratch_bytes);
		memset(scratch, 0xFF, scratch_bytes);
		*outcome = smlm_verify_code(code, scratch, scratch_bytes,
		    breach);
		free(scratch);
	}
	free(starts);
	free(constants_copy);
	free(shapes_copy);
	free(code_copy);
	free(table_copy);
	return (admitted);
}

/* Whether the verifier gives v the verdict spec/isa derives for it. */
static bool
verdict_holds(const smlm_vector_t *v)
{
	smlm_verifier_outcome_t outcome;
	smlm_breach_t breach = { .kind = 0 };

	if (!verify_vector(v, SIZE_MAX, &outcome, &breach))
		return (false);
	if (v->verified)
		return (outcome == SMLM_VERIFIED);
	if (outcome != SMLM_BREACHED || breach.kind != v->breach.kind)
		return (false);
	if (breach.kind == SMLM_BREACH_CONSTANT)
		return (breach.constant.rule == v->breach.constant.rule &&
		    breach.constant.offset == v->breach.constant.offset);
	return (breach.instruction.rule == v->breach.instruction.rule &&
	    breach.instruction.function.raw ==
	    v->breach.instruction.function.raw &&
	    breach.instruction.pc.raw == v->breach.instruction.pc.raw);
}

static void
test_vectors(smlm_unit_t *unit)
{
	const smlm_vector_t *v;
	size_t i, judged, breached;

	judged = breached = 0;
	for (i = 0; i < VECTOR_COUNT + SHAPED_PROGRAM_COUNT +
	    MESSAGE_VECTOR_COUNT; i++) {
		v = i < VECTOR_COUNT ? &smlm_vectors[i] :
		    i < VECTOR_COUNT + SHAPED_PROGRAM_COUNT ?
		    &smlm_shaped_programs[i - VECTOR_COUNT] :
		    &smlm_message_vectors[i - VECTOR_COUNT -
		    SHAPED_PROGRAM_COUNT];
		if (v->verdict != SMLM_VECTOR_ADMITTED)
			continue;
		judged++;
		if (!v->verified)
			breached++;
		if (!verdict_holds(v))
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
	}
	/*
	 * The oracle is not empty: the four forbidden samples of the balance
	 * (the loop, the branch target, the short and the zero RESERVE) and
	 * programs it passes.
	 */
	SMLM_CHECK(unit, breached >= 4);
	SMLM_CHECK(unit, judged > breached);
	v = smlm_vector_named("isa/allocation/reservation_loop");
	SMLM_CHECK(unit, v != NULL && !v->verified && v->breach.instruction.pc.raw == 2);
}

/*
 * The verifier's verdict on every constant sample admission admits: the
 * least offset of a constant holding a reference that names no object
 * start (into a constant, at no word, to the process block, past the
 * section, in a run's element), and a pass for samples whose references
 * are null or name starts (shared, a cycle).  The seeded fault
 * any_image_word passes a reference into the middle of a constant.
 */
static void
test_constant_vectors(smlm_unit_t *unit)
{
	const smlm_vector_t *v;
	size_t i, judged, breached;

	judged = breached = 0;
	for (i = 0; i < CONSTANT_VECTOR_COUNT; i++) {
		v = &smlm_constant_vectors[i];
		if (v->verdict != SMLM_VECTOR_ADMITTED)
			continue;
		judged++;
		if (!v->verified)
			breached++;
		if (!verdict_holds(v))
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
	}
	SMLM_CHECK(unit, breached >= 5);
	SMLM_CHECK(unit, judged > breached);
}

/*
 * Too little scratch, by one byte, is refused before the scratch is read
 * or written.
 */
static void
test_scratch_too_small(smlm_unit_t *unit)
{
	const smlm_vector_t *v = smlm_vector_named("isa/allocation/allocation");
	smlm_verifier_outcome_t outcome = SMLM_VERIFIED;
	smlm_breach_t breach = { .kind = 0 };
	size_t need;

	SMLM_CHECK(unit, v != NULL);
	need = (v->code_bytes / SMLM_ISA_CODE_UNIT_BYTES + 7) / 8;
	SMLM_CHECK(unit, need > 0);
	SMLM_CHECK(unit, verify_vector(v, need - 1, &outcome, &breach));
	SMLM_CHECK_EQ(unit, outcome, SMLM_VERIFIER_SCRATCH_TOO_SMALL);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_vectors),
	SMLM_UNIT_CASE(test_constant_vectors),
	SMLM_UNIT_CASE(test_scratch_too_small),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
