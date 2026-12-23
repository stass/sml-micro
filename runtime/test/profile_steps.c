/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Runs every process of smlm_process_vectors.h that ends without a fault,
 * once, under the interpreter it is linked with: the part of a
 * profile of the runtime (bench/profile.rb) that holds the steps no
 * benchmark program takes.  A process that ends in a fault is left out, so
 * the paths of the faults stay the ones that never ran.
 *
 * Prints the count of processes run, and exits 0 when none was refused or
 * faulted.
 */

#include <stdio.h>
#include <stdlib.h>

#include "admission.h"
#include "interp.h"
#include "least_quotas.h"
#include "memory.h"
#include "smlm_process_vectors.h"
#include "unit.h"
#include "units.h"
#include "unstopped.h"

/*
 * The fuel of a call: more than the processes that end take, and few steps
 * for those that loop for ever.
 */
#define	CALL_FUEL	2048

/* Whether p started and then ended or spent a call's fuel, without a fault. */
static bool
runs(const smlm_process_vector_t *p)
{
	const smlm_vector_t *v = p->program;
	smlm_sections_t sections = {
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
		.table = v->table,
		.code = v->code,
		.table_bytes = v->table_bytes,
		.code_bytes = v->code_bytes,
		.constants = v->constants,
		.constants_bytes = v->constants_bytes,
	};
	size_t scratch_bytes = smlm_admission_scratch_bytes(v->code_bytes, 0);
	uint8_t *scratch = smlm_unit_alloc(scratch_bytes);
	uint32_t *stack = smlm_unit_alloc(p->stack_words * sizeof(*stack));
	smlm_memory_t *memory = smlm_unit_alloc(sizeof(*memory));
	smlm_process_storage_t storage;
	smlm_code_storage_t code_storage;
	const smlm_code_t *code;
	smlm_process_t *process;
	smlm_refusal_t refusal;
	smlm_call_t end;
	bool ran = false;

	if (smlm_memory_lend(memory, &sections) &&
	    smlm_admit(v->role, &sections, scratch, scratch_bytes,
	    &code_storage, &code, &refusal) == SMLM_ADMITTED &&
	    smlm_memory_open(memory, code) &&
	    smlm_process_start(&(smlm_start_t){
		.code = code,
		.objects = memory->objects,
		.stack = stack,
		.entry = smlm_function_id(p->entry),
		.stack_words = smlm_words(p->stack_words),
		.scratch_bytes = p->scratch,
	    }, &storage, &process).started) {
		do
			end = smlm_interpret(process, smlm_fuel(CALL_FUEL),
			    &smlm_unstopped);
		while (end.result == SMLM_ISA_RESULT_YIELDED);
		ran = end.result != SMLM_ISA_RESULT_FAULTED;
	}
	free(memory);
	free(stack);
	free(scratch);
	return (ran);
}

int
main(void)
{
	const size_t count =
	    sizeof(smlm_process_vectors) / sizeof(smlm_process_vectors[0]);
	const smlm_process_vector_t *p;
	unsigned run = 0;

	for (size_t i = 0; i < count; i++) {
		p = &smlm_process_vectors[i];
		if (p->fault != 0)
			continue;
		if (!runs(p)) {
			fprintf(stderr, "profile_steps: %s did not start, or "
			    "faulted\n", p->name);
			return (1);
		}
		run++;
	}
	printf("%u processes\n", run);
	return (0);
}
