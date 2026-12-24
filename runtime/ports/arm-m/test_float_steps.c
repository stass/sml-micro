/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The float vectors on a firmware as linked (port_test.h): every vector of
 * the specification, applied by the interpreter's own float steps with
 * whatever the build computes them, the core's instructions or the run-time
 * library's helpers.  The vectors come as processes of small programs
 * (smlm_float_step_vectors.h, generated); each must end as the specification's
 * run of it does, with the same words in its stack, bit for bit.
 *
 * Seed: SMLM_FLOAT_STEPS_SEED_WRONG_WORD expects another last word of the last
 * process.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "port_test.h"
#include "smlm_float_step_vectors.h"
#include "smlm_image.h"
#include "unstopped.h"

#define	COUNT(array)	(sizeof(array) / sizeof((array)[0]))

/* The steps' cost is bounded by the vectors' layout, far below this. */
#define	FUEL		1000u

/* The quota section: a message limit of 64 bytes, and no process class. */
static const uint8_t quotas[SMLM_IMAGE_APP_QUOTA_SIZE] = { 64 };

/* Aligned for a pointer, as admission asks. */
alignas(8) static uint8_t scratch[SMLM_FLOAT_STEP_CODE_BYTES];
static smlm_code_storage_t code_storage;
static smlm_process_storage_t process_storage;
static uint32_t stack[SMLM_FLOAT_STEP_STACK_WORDS];

static const smlm_code_t *
admit(const smlm_float_step_program_t *program)
{
	const smlm_sections_t sections = {
		.table = program->table,
		.table_bytes = program->table_bytes,
		.code = program->code,
		.code_bytes = program->code_bytes,
		.quotas = quotas,
		.quotas_bytes = sizeof(quotas),
	};
	const smlm_code_t *code;
	smlm_refusal_t refusal;

	if (smlm_admission_scratch_bytes(program->code_bytes, 0) >
	    sizeof(scratch) ||
	    smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch, sizeof(scratch),
	    &code_storage, &code, &refusal) != SMLM_ADMITTED)
		return (NULL);
	return (code);
}

/* The word the specification's run leaves in a slot of a process. */
static uint32_t
expected_word(uint32_t index, uint32_t slot)
{
	const smlm_float_step_process_t *p = &smlm_float_step_processes[index];
	uint32_t word = smlm_float_step_words[p->first_word + slot];

#ifdef SMLM_FLOAT_STEPS_SEED_WRONG_WORD
	if (index == COUNT(smlm_float_step_processes) - 1 &&
	    slot == p->words - 1u)
		word ^= 1u;
#endif
	return (word);
}

/*
 * Runs a process from its start to its end and compares both.  A failure
 * names the process, and the first slot that differs with the word it holds.
 */
static bool
run_process(const smlm_code_t *code, uint32_t index)
{
	const smlm_float_step_process_t *p = &smlm_float_step_processes[index];
	const smlm_start_t request = {
		.code = code,
		.stack = stack,
		.entry = smlm_function_id(p->entry),
		.stack_words = smlm_words(p->words),
	};
	smlm_process_t *process;
	smlm_call_t end;

	if (!smlm_process_start(&request, &process_storage, &process).started)
		return (smlm_port_test_fail("float_steps", "not started",
		    index));
	end = smlm_interpret(process, smlm_fuel(FUEL), &smlm_unstopped);
	if (p->faults ? end.result != SMLM_ISA_RESULT_FAULTED ||
	    (uint32_t)end.fault != p->fault :
	    end.result != SMLM_ISA_RESULT_HALTED)
		return (smlm_port_test_fail("float_steps", "ended otherwise",
		    index));
	for (uint32_t slot = 0; slot < p->words; slot++) {
		if (stack[slot] == expected_word(index, slot))
			continue;
		(void)smlm_port_test_fail("float_steps", "process", index);
		(void)smlm_port_test_fail("float_steps", "slot", slot);
		return (smlm_port_test_fail("float_steps", "holds",
		    stack[slot]));
	}
	return (true);
}

bool
smlm_port_test_run(void)
{
	const smlm_code_t *code = NULL;
	uint32_t admitted = UINT32_MAX;
	bool ok = true;

	for (uint32_t i = 0; i < COUNT(smlm_float_step_processes); i++) {
		uint32_t program = smlm_float_step_processes[i].program;

		smlm_port_test_pass();
		if (program != admitted) {
			code = admit(&smlm_float_step_programs[program]);
			admitted = program;
		}
		if (code == NULL)
			return (smlm_port_test_fail("float_steps",
			    "program refused", program));
		/* Every process runs, so that a report names every failure. */
		ok = run_process(code, i) && ok;
	}
	smlm_port_test_value("float_steps", "vectors",
	    SMLM_FLOAT_STEP_VECTORS);
	return (smlm_port_test_report("float_steps", ok));
}

/* No device interrupts. */
void
smlm_port_test_device_irq(void)
{
}
