/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of admission and of the interpreter in the gate.  Its
 * corpus is the seed corpus of fuzz_seeds.h, the one make soak starts its
 * fuzzing engine from: each seed gives the verdict of its specification
 * through the target, together they reach every rule the target can reach,
 * and the admitted ones run, reaching every result of a call.  The two
 * bounds on counts need more input than the target takes and are
 * test_admission's.
 * Findings of a fuzzing run are committed under fuzz/admission/ and
 * replayed here.
 */

/* opendir and readdir, which glibc declares only for POSIX. */
#define	_POSIX_C_SOURCE	200809L

#include <dirent.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "fuzz_admission.h"
#include "fuzz_seeds.h"
#include "unit.h"

static bool
same_refusal(const smlm_refusal_t *got, const smlm_refusal_t *want)
{
	if (got->kind != want->kind)
		return (false);
	if (want->kind == SMLM_REFUSAL_FORM)
		return (got->form.rule == want->form.rule &&
		    got->form.names_function ==
		    want->form.names_function &&
		    got->form.function.raw == want->form.function.raw);
	return (got->instruction.rule == want->instruction.rule &&
	    got->instruction.function.raw ==
	    want->instruction.function.raw &&
	    got->instruction.pc.raw == want->instruction.pc.raw);
}

/*
 * Every vector through the target gives its verdict, the vectors reach
 * every instruction rule and every rule on form, and their runs reach every
 * result of a call but the wait of a process that others can reach.
 */
static void
test_corpus_is_the_vectors(smlm_unit_t *unit)
{
	static uint8_t input[SMLM_FUZZ_MAX_INPUT];
	bool form[SMLM_IMAGE_FORM_RULE_COUNT + 1] = { false };
	bool instruction[SMLM_ISA_REASON_COUNT + 1] = { false };
	bool result[SMLM_ISA_RESULT_COUNT + 1] = { false };
	smlm_admission_outcome_t outcome;
	smlm_fuzz_report_t report;
	const smlm_refusal_t *refusal;
	const smlm_vector_t *v;
	size_t i, size;

	for (i = 0; i < SMLM_FUZZ_SEED_COUNT; i++) {
		v = smlm_fuzz_seed_vector(i);
		SMLM_CHECK(unit, smlm_fuzz_seed(v, input, &size));
		outcome = smlm_fuzz_admission(input, size, &report);
		refusal = &report.refusal;
		for (size_t r = 1; r <= SMLM_ISA_RESULT_COUNT; r++)
			result[r] = result[r] || report.results[r];
		if (v->verdict == SMLM_VECTOR_REFUSED) {
			if (outcome != SMLM_REFUSED ||
			    !same_refusal(refusal, &v->refusal))
				smlm_unit_fail(unit, __FILE__, __LINE__,
				    v->name);
			else if (refusal->kind == SMLM_REFUSAL_FORM)
				form[refusal->form.rule] = true;
			else
				instruction[
				    refusal->instruction.rule] = true;
		} else if (v->verdict == SMLM_VECTOR_ADMITTED &&
		    outcome != SMLM_ADMITTED) {
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
		} else if (v->verdict == SMLM_VECTOR_WELL_FORMED &&
		    outcome == SMLM_REFUSED &&
		    refusal->kind == SMLM_REFUSAL_FORM) {
			smlm_unit_fail(unit, __FILE__, __LINE__, v->name);
		}
	}
	for (i = 1; i <= SMLM_IMAGE_FORM_RULE_COUNT; i++)
		SMLM_CHECK(unit, form[i]);
	/*
	 * No image of the target has a descriptor, nor a row that names one,
	 * and the runtime's table has no row that names a need.
	 */
	for (i = 1; i <= SMLM_ISA_REASON_COUNT; i++)
		SMLM_CHECK(unit, instruction[i] !=
		    (i == SMLM_ISA_REASON_DESCRIPTOR_OUT_OF_RANGE ||
		    i == SMLM_ISA_REASON_NEED_OUT_OF_RANGE ||
		    i == SMLM_ISA_REASON_OPERATION_OUT_OF_RANGE));
	for (i = 1; i <= SMLM_ISA_RESULT_COUNT; i++)
		SMLM_CHECK(unit, result[i] !=
		    (i == SMLM_ISA_RESULT_WAITING));
}

/*
 * No byte and one to three zero bytes are each code with no function and no
 * table, which admission admits and the start refuses.
 */
static void
test_short_inputs(smlm_unit_t *unit)
{
	static const uint8_t zeros[3] = { 0, 0, 0 };
	smlm_fuzz_report_t report;
	size_t size;

	for (size = 0; size <= sizeof(zeros); size++) {
		SMLM_CHECK_EQ(unit, smlm_fuzz_admission(size == 0 ? NULL :
		    zeros, size, &report), SMLM_ADMITTED);
		SMLM_CHECK(unit, !report.start.started);
		SMLM_CHECK_EQ(unit, report.start.refused,
		    SMLM_ISA_CLASS_RULE_ENTRY_FUNCTION_MISSING);
	}
}

/* Every committed finding replays without a crash or a report. */
static void
test_findings_replay(smlm_unit_t *unit)
{
	static uint8_t input[SMLM_FUZZ_MAX_INPUT];
	char path[1024];
	struct dirent *entry;
	smlm_fuzz_report_t report;
	FILE *file;
	DIR *dir;
	size_t size;
	int n;

	dir = opendir(SMLM_FUZZ_FINDINGS);
	SMLM_CHECK(unit, dir != NULL);
	while ((entry = readdir(dir)) != NULL) {
		if (entry->d_name[0] == '.' ||
		    strcmp(entry->d_name, "README.md") == 0)
			continue;
		n = snprintf(path, sizeof(path), "%s/%s", SMLM_FUZZ_FINDINGS,
		    entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(path) ||
		    (file = fopen(path, "rb")) == NULL) {
			smlm_unit_fail(unit, __FILE__, __LINE__,
			    entry->d_name);
			continue;
		}
		size = fread(input, 1, sizeof(input), file);
		fclose(file);
		(void)smlm_fuzz_admission(input, size, &report);
	}
	closedir(dir);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_corpus_is_the_vectors),
	SMLM_UNIT_CASE(test_short_inputs),
	SMLM_UNIT_CASE(test_findings_replay),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
