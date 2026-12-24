/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter over the timed loop (measure_loop.h), called directly: the
 * program admitted, a process started at its entry, and one call to its
 * HALT.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "measure.h"
#include "measure_loop.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_loop.h"
#include "units.h"
#include "unstopped.h"

static const uint8_t loop_code[] = { SMLM_LOOP_CODE };

static_assert(sizeof(loop_code) == SMLM_LOOP_BYTES, "the timed loop's size");

/* The function table: one function, its entry at 0 and its last slot. */
static const uint8_t table[] = { 0, 0, 0, SMLM_LOOP_SLOTS - 1 };
static const uint32_t sum = (uint32_t)SMLM_LOOP_ROUNDS *
    (SMLM_LOOP_ROUNDS + 1) / 2;

/* The quota section: a message limit of 64 bytes, and no process class. */
static const uint8_t quotas[SMLM_IMAGE_APP_QUOTA_SIZE] = { 64 };

static uint8_t scratch[SMLM_LOOP_BYTES];
static smlm_code_storage_t code_storage;
static smlm_process_storage_t process_storage;
static uint32_t slots[SMLM_LOOP_SLOTS];

/* How far the stack grew in each admission and in each interpreter's call. */
static smlm_measure_figure_t stack_admit, stack_interpret;

const uint8_t *
smlm_measure_loop_code(void)
{
	return (loop_code);
}

const smlm_code_t *
smlm_measure_loop_admit(const uint8_t code[])
{
	const smlm_sections_t sections = {
		.table = table,
		.table_bytes = sizeof(table),
		.code = code,
		.code_bytes = SMLM_LOOP_BYTES,
		.quotas = quotas,
		.quotas_bytes = sizeof(quotas),
	};
	const smlm_code_t *admitted;
	smlm_refusal_t refusal;

	smlm_measure_stack_paint();
	if (smlm_admission_scratch_bytes(SMLM_LOOP_BYTES, 0) > sizeof(scratch) ||
	    smlm_admit(SMLM_ISA_ROLE_TEST, &sections, scratch,
	    sizeof(scratch), &code_storage, &admitted, &refusal) !=
	    SMLM_ADMITTED)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the program was refused");
	smlm_measure_sample_mark(&stack_admit);
	return (admitted);
}

smlm_process_t *
smlm_measure_loop_start(const smlm_code_t *admitted)
{
	const smlm_start_t request = {
		.code = admitted,
		.stack = slots,
		.entry = smlm_function_id(0),
		.stack_words = smlm_words(SMLM_LOOP_SLOTS),
	};
	smlm_process_t *process;

	if (!smlm_process_start(&request, &process_storage, &process).started)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the process did not start");
	return (process);
}

void
smlm_measure_loop_check(smlm_call_t call)
{
	if (call.result != SMLM_ISA_RESULT_HALTED || call.value != sum)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE,
		    "the loop's sum is wrong");
}

void
smlm_measure_loop(const char *name, const uint8_t code[])
{
	const smlm_code_t *admitted = smlm_measure_loop_admit(code);
	smlm_measure_figure_t figure = { 0 };
	smlm_measure_edge_t open = smlm_measure_edge();

	for (int i = 0; i < SMLM_MEASURE_LOOP_CALLS; i++) {
		smlm_process_t *process = smlm_measure_loop_start(admitted);
		smlm_call_t call;
		uint32_t start;

		smlm_measure_stack_paint();
		start = smlm_measure_cycles();
		call = smlm_interpret(process,
		    smlm_fuel(SMLM_MEASURE_LOOP_FUEL), &smlm_unstopped);
		smlm_measure_sample(&figure, smlm_measure_cycles() - start);
		smlm_measure_sample_mark(&stack_interpret);
		smlm_measure_loop_check(call);
	}
	smlm_measure_window_close(name, open);
	smlm_measure_write_figure(name, "cycles", SMLM_LOOP_DISPATCHES,
	    &figure);
}

void
smlm_measure_loop_stacks(void)
{
	smlm_measure_write_figure("stack_admit", "bytes", 1, &stack_admit);
	smlm_measure_write_figure("stack_interpret", "bytes", 1,
	    &stack_interpret);
}
