/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The measurement of compiled programs (measure_programs.h).  The build
 * gives the process's memory: SMLM_MEASURE_HEAP_WORDS, a multiple of 32, and
 * SMLM_MEASURE_PROCESS_WORDS, its stack.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "container.h"
#include "interp.h"
#include "measure.h"
#include "measure_programs.h"
#include "object.h"
#include "object_block.h"
#include "smlm_isa.h"
#include "units.h"
#include "unstopped.h"
#include "verifier.h"

enum {
	/* The largest image's code, constants and working memory. */
	CODE_BYTES = 8192,
	START_WORDS = 256,
	WORK_BYTES = 16384,
	/* The object memory's scratch, as much as the bench runner's. */
	SCRATCH_WORDS = 1024,
	/* More than any program here spends. */
	WHOLE = 1 << 30,
	NAME_BYTES = 80,
};

static alignas(8) uint8_t work[WORK_BYTES];
static uint32_t starts[START_WORDS];
static smlm_advance_t advances[CODE_BYTES / SMLM_ISA_CODE_UNIT_BYTES];
static uint32_t stack[SMLM_MEASURE_PROCESS_WORDS];
static uint32_t block[OBJECT_BLOCK_WORDS(SMLM_MEASURE_HEAP_WORDS,
    SCRATCH_WORDS)];
static smlm_code_storage_t code_storage;
static smlm_objects_storage_t objects_storage;
static smlm_objects_t *objects;
static smlm_process_storage_t process_storage;

static void
require(bool held, const char *what)
{
	if (!held)
		smlm_measure_give_up(SMLM_MEASURE_IMPOSSIBLE, what);
}

static const smlm_code_t *
admit(const smlm_measure_program_t *program, bool by_block)
{
	smlm_container_t container;
	smlm_sections_t sections;
	const smlm_code_t *code;
	smlm_refusal_t refusal;
	smlm_breach_t breach;
	size_t count;

	require(smlm_container_read(program->image, program->bytes,
	    &container) == SMLM_CONTAINER_ACCEPTED, "the container was refused");
	sections = smlm_image_sections(&container);
	sections.start_words =
	    smlm_admission_start_words(sections.constants_bytes);
	sections.starts = starts;
	count = smlm_admission_advance_count(sections.code_bytes);
	require(sections.start_words <= START_WORDS &&
	    count <= sizeof(advances) / sizeof(advances[0]) &&
	    smlm_admission_scratch_bytes(sections.code_bytes) <= sizeof(work),
	    "the image needs more memory than the firmware lends");
	require(smlm_admit(SMLM_ISA_ROLE_APP, &sections, work, sizeof(work),
	    by_block ? advances : NULL, by_block ? count : 0, &code_storage,
	    &code, &refusal) == SMLM_ADMITTED, "admission refused the image");
	require(smlm_verifier_scratch_bytes(code) <= sizeof(work) &&
	    smlm_verify_code(code, work, sizeof(work), &breach) ==
	    SMLM_VERIFIED, "the verifier refused the image");
	return (code);
}

/* A process of code at the program's main, in an empty object memory. */
static smlm_process_t *
start(const smlm_code_t *code)
{
	const smlm_block_layout_t layout =
	    object_block_layout(SMLM_MEASURE_HEAP_WORDS, SCRATCH_WORDS);
	smlm_start_t request = {
		.code = code,
		.stack = stack,
		.entry = smlm_function_id(0),
		.stack_words = smlm_words(SMLM_MEASURE_PROCESS_WORDS),
		.scratch_bytes = SCRATCH_WORDS * sizeof(uint32_t),
	};
	smlm_process_t *process;

	require(smlm_objects_init(&objects_storage, block,
	    sizeof(block) / sizeof(block[0]), &layout, code, &request.objects),
	    "the object memory's layout was refused");
	objects = request.objects;
	require(smlm_process_start(&request, &process_storage,
	    &process).started, "the process did not start");
	return (process);
}

/*
 * The process run to its end, quantum per call, or what the pending step
 * needs when that is more; the last call's answer.
 */
static smlm_call_t
run(smlm_process_t *process, uint32_t quantum)
{
	uint32_t given = quantum;

	for (;;) {
		smlm_call_t got = smlm_interpret(process, smlm_fuel(given),
		    &smlm_unstopped);

		if (got.result != SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    got.result != SMLM_ISA_RESULT_YIELDED)
			return (got);
		given = got.result == SMLM_ISA_RESULT_OUT_OF_FUEL &&
		    got.needed.raw > quantum ? got.needed.raw : quantum;
	}
}

static void
check(const smlm_measure_program_t *program, smlm_call_t end)
{
	require(end.result == SMLM_ISA_RESULT_RETURNED && end.words == 1 &&
	    stack[0] == program->returned, "the program's result is wrong");
}

/* PROGRAM and suffix, joined, in name. */
static const char *
join(char name[static NAME_BYTES], const char *program, const char *charging,
    const char *suffix)
{
	const char *parts[] = { program, charging, suffix };
	size_t length = 0;

	for (size_t i = 0; i < sizeof(parts) / sizeof(parts[0]); i++)
		for (const char *c = parts[i];
		    *c != '\0' && length < NAME_BYTES - 1; c++)
			name[length++] = *c;
	name[length] = '\0';
	return (name);
}

static void
time_program(const smlm_measure_program_t *program, const smlm_code_t *code,
    const char *name, uint32_t quantum)
{
	smlm_measure_figure_t figure = { 0 };
	smlm_process_t *process = start(code);
	smlm_measure_edge_t open = smlm_measure_edge();
	uint32_t from = smlm_measure_cycles();
	smlm_call_t end = run(process, quantum);

	smlm_measure_sample(&figure, smlm_measure_cycles() - from);
	smlm_measure_window_close(name, open);
	check(program, end);
	smlm_measure_write_figure(name, "cycles", program->steps, &figure);
}

/* The collections the run before finished. */
static void
write_collections(const char *name)
{
	smlm_measure_figure_t figure = { 0 };

	smlm_measure_sample(&figure,
	    (uint32_t)smlm_objects_collections(objects).count);
	smlm_measure_write_figure(name, "events", 1, &figure);
}

static void
count_events(const smlm_measure_program_t *program, const smlm_code_t *code,
    const char *charging)
{
	const char *event;

	for (size_t e = 0; (event = smlm_measure_event_name(e)) != NULL; e++) {
		smlm_measure_figure_t figure = { 0 };
		smlm_process_t *process = start(code);
		char name[NAME_BYTES];
		smlm_call_t end;

		smlm_measure_event_start(e);
		end = run(process, SMLM_ISA_TURN_SIZE);
		smlm_measure_sample(&figure, smlm_measure_event_stop());
		check(program, end);
		smlm_measure_write_figure(join(name, program->name, charging,
		    event), "events", program->steps, &figure);
	}
}

void
smlm_measure_run_programs(void)
{
	for (size_t i = 0; i < smlm_measure_program_count; i++) {
		const smlm_measure_program_t *program =
		    &smlm_measure_programs[i];
		char name[NAME_BYTES];

		for (int by_block = 0; by_block < 2; by_block++) {
			const smlm_code_t *code = admit(program, by_block);
			const char *charging = by_block ? "_block_" : "_step_";

			time_program(program, code, join(name, program->name,
			    charging, "turn"), SMLM_ISA_TURN_SIZE);
			time_program(program, code, join(name, program->name,
			    charging, "whole"), WHOLE);
			write_collections(join(name, program->name, charging,
			    "collections"));
			count_events(program, code, charging);
		}
	}
}
