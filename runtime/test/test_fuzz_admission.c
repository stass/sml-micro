/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of admission and of the interpreter in the gate.  Its
 * corpus is the admission vectors, encoded in the target's input format with
 * one schedule: each gives the verdict of its specification through the
 * target, together they reach every rule the target can reach, and the
 * admitted ones run, reaching every result of a call.  The two bounds on
 * counts need more input than the target takes and are test_admission's.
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
#include "smlm_admission_vectors.h"
#include "unit.h"

#define	VECTOR_COUNT	(sizeof(smlm_vectors) / sizeof(smlm_vectors[0]))

/*
 * The schedule of every vector: quanta of 2, 1 and 0 in turn, so that a step
 * of cost 2 runs out of fuel under 1 and every step under 0, and every
 * process of spec/isa still ends or yields within the calls the target
 * makes.
 */
static const uint8_t schedule[] = { 2, 1, 0 };

/*
 * The vector as an input of the target, in input, or false when its table
 * or its size is beyond what the target takes.
 */
static bool
encode(const smlm_vector_t *v, uint8_t input[SMLM_FUZZ_MAX_INPUT],
    size_t *size)
{
	size_t at;

	if (v->table_bytes > SMLM_FUZZ_MAX_TABLE ||
	    v->code_bytes > SMLM_FUZZ_MAX_INPUT - 3 - v->table_bytes -
	    sizeof(schedule))
		return (false);
	input[0] = v->role == SMLM_ISA_ROLE_TEST ? 1 : 0;
	input[1] = (uint8_t)v->table_bytes;
	input[2] = sizeof(schedule);
	at = 3;
	if (v->table_bytes > 0)
		memcpy(input + at, v->table, v->table_bytes);
	at += v->table_bytes;
	memcpy(input + at, schedule, sizeof(schedule));
	at += sizeof(schedule);
	if (v->code_bytes > 0)
		memcpy(input + at, v->code, v->code_bytes);
	*size = at + v->code_bytes;
	return (true);
}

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
 * result of a call.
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

	for (i = 0; i < VECTOR_COUNT; i++) {
		v = &smlm_vectors[i];
		SMLM_CHECK(unit, encode(v, input, &size));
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
	for (i = 1; i <= SMLM_ISA_REASON_COUNT; i++)
		SMLM_CHECK(unit, instruction[i]);
	for (i = 1; i <= SMLM_ISA_RESULT_COUNT; i++)
		SMLM_CHECK(unit, result[i]);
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
		SMLM_CHECK_EQ(unit, report.start,
		    SMLM_ENTRY_FUNCTION_MISSING);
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
