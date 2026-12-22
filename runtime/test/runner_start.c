/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The start of one process for the private runners: runner_start.h.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "runner_start.h"
#include "smlm_image.h"
#include "units.h"
#include "verifier.h"

/*
 * The object memory's block: the null word, then the heap, the scratch,
 * the start map of each, one bit per word of its space, and the
 * collector's mark bitmap, block table and mark stack; the assertion below
 * keeps every size a whole number of words.
 */
#define	SCRATCH_WORDS	((uint32_t)(RUNNER_SCRATCH_BYTES / sizeof(uint32_t)))
#define	HEAP_AT		UINT32_C(1)
#define	SCRATCH_AT	(HEAP_AT + RUNNER_HEAP_WORDS)
#define	HEAP_MAP_AT	(SCRATCH_AT + SCRATCH_WORDS)
#define	SCRATCH_MAP_AT	(HEAP_MAP_AT + RUNNER_HEAP_WORDS / 32)
#define	MARK_AT		(SCRATCH_MAP_AT + SCRATCH_WORDS / 32)
#define	BLOCKS_AT	(MARK_AT + RUNNER_HEAP_WORDS / 32)
#define	MARK_STACK_AT	(BLOCKS_AT + RUNNER_HEAP_WORDS / 32)
#define	MARK_ENTRIES	UINT32_C(32)
#define	BLOCK_WORDS	(MARK_STACK_AT + 2 * MARK_ENTRIES)

static const smlm_block_layout_t block_layout = {
	.heap_at = HEAP_AT,
	.heap_words = RUNNER_HEAP_WORDS,
	.heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT,
	.scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
	.mark_at = MARK_AT,
	.blocks_at = BLOCKS_AT,
	.mark_stack_at = MARK_STACK_AT,
	.mark_stack_entries = MARK_ENTRIES,
};

static_assert(RUNNER_HEAP_WORDS % 32 == 0 && SCRATCH_WORDS % 32 == 0 &&
    RUNNER_SCRATCH_BYTES % sizeof(uint32_t) == 0,
    "each space and start map is a whole number of words");

static const char	*class_rule_name(smlm_isa_class_rule_t rule);
static const char	*constant_rule_name(smlm_image_constant_rule_t rule);
static const char	*form_rule_name(smlm_image_form_rule_t rule);
[[noreturn]] static void no_memory(const char *tool);
static void		 print_refusal(const smlm_refusal_t *refusal);
static const char	*reason_name(smlm_isa_reason_t reason);
static const char	*root_map_rule_name(smlm_image_root_map_rule_t rule);
static const char	*shape_rule_name(smlm_image_shape_rule_t rule);
static bool		 verified(const char *tool, const smlm_code_t *code);
static const char	*verifier_rule_name(smlm_isa_verifier_rule_t rule);

#define	NAME_CASE(enumerator, name)	case enumerator: return (#name);

const char *
runner_fault_name(smlm_isa_fault_t fault)
{
	switch (fault) {
	SMLM_ISA_FAULT_LIST(NAME_CASE)
	}
	return ("unknown_fault");
}

static const char *
constant_rule_name(smlm_image_constant_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_CONSTANT_RULE_LIST(NAME_CASE)
	}
	return ("unknown_constant_rule");
}

static const char *
root_map_rule_name(smlm_image_root_map_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_ROOT_MAP_RULE_LIST(NAME_CASE)
	}
	return ("unknown_root_map_rule");
}

static const char *
verifier_rule_name(smlm_isa_verifier_rule_t rule)
{
	switch (rule) {
	SMLM_ISA_VERIFIER_RULE_LIST(NAME_CASE)
	}
	return ("unknown_verifier_rule");
}

static const char *
form_rule_name(smlm_image_form_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_FORM_RULE_LIST(NAME_CASE)
	}
	return ("unknown_form_rule");
}

static const char *
shape_rule_name(smlm_image_shape_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_SHAPE_RULE_LIST(NAME_CASE)
	}
	return ("unknown_shape_rule");
}

static const char *
reason_name(smlm_isa_reason_t reason)
{
	switch (reason) {
	SMLM_ISA_REASON_LIST(NAME_CASE)
	}
	return ("unknown_reason");
}

static const char *
class_rule_name(smlm_isa_class_rule_t rule)
{
	switch (rule) {
	SMLM_ISA_CLASS_RULE_LIST(NAME_CASE)
	}
	return ("unknown_class_rule");
}

static void
no_memory(const char *tool)
{
	fprintf(stderr, "%s: out of memory\n", tool);
	exit(RUNNER_STATUS_USAGE);
}

bool
runner_admit(const char *tool, const smlm_sections_t *sections,
    bool block_charging, runner_lent_t *lent)
{
	smlm_refusal_t refusal;
	smlm_admission_outcome_t outcome;
	size_t scratch_bytes, count;
	void *scratch;

	*lent = (runner_lent_t){ .code = NULL };
	scratch_bytes = smlm_admission_scratch_bytes(sections->code_bytes);
	count = smlm_admission_advance_count(sections->code_bytes);
	/* malloc(0) may return NULL; one more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	lent->advances = block_charging ?
	    calloc(count + 1, sizeof(*lent->advances)) : NULL;
	lent->stack = calloc(RUNNER_STACK_WORDS, sizeof(*lent->stack));
	lent->block = calloc(BLOCK_WORDS, sizeof(*lent->block));
	if (scratch == NULL || lent->stack == NULL || lent->block == NULL ||
	    (block_charging && lent->advances == NULL))
		no_memory(tool);
	outcome = smlm_admit(SMLM_ISA_ROLE_APP, sections, scratch,
	    scratch_bytes, lent->advances, lent->advances == NULL ? 0 : count,
	    &lent->code_storage, &lent->code, &refusal);
	free(scratch);
	if (outcome == SMLM_ADMITTED && verified(tool, lent->code))
		return (true);
	if (outcome != SMLM_ADMITTED && outcome != SMLM_REFUSED) {
		/* The memory lent is what admission asked for: a runner bug. */
		fprintf(stderr, "%s: admission gave no verdict (outcome %d)\n",
		    tool, (int)outcome);
		exit(RUNNER_STATUS_USAGE);
	}
	if (outcome == SMLM_REFUSED)
		print_refusal(&refusal);
	runner_release(lent);
	return (false);
}

void
runner_release(runner_lent_t *lent)
{
	free(lent->advances);
	free(lent->stack);
	free(lent->block);
	*lent = (runner_lent_t){ .code = NULL };
}

/*
 * Prints admission's refusal as one line, the rule by its name and what it
 * names: each kind reads only its own member of the refusal.
 */
static void
print_refusal(const smlm_refusal_t *refusal)
{
	switch (refusal->kind) {
	case SMLM_REFUSAL_FORM:
		if (refusal->form.names_function)
			printf("refused at admission: %s, function %lu\n",
			    form_rule_name(refusal->form.rule),
			    (unsigned long)refusal->form.function.raw);
		else
			printf("refused at admission: %s\n",
			    form_rule_name(refusal->form.rule));
		return;
	case SMLM_REFUSAL_INSTRUCTION:
		printf("refused at admission: %s, function %lu, pc %lu\n",
		    reason_name(refusal->instruction.rule),
		    (unsigned long)refusal->instruction.function.raw,
		    (unsigned long)refusal->instruction.pc.raw);
		return;
	case SMLM_REFUSAL_SHAPE:
		if (refusal->shape.names_shape)
			printf("refused at admission: %s, shape %lu\n",
			    shape_rule_name(refusal->shape.rule),
			    (unsigned long)refusal->shape.shape.raw);
		else
			printf("refused at admission: %s\n",
			    shape_rule_name(refusal->shape.rule));
		return;
	case SMLM_REFUSAL_CONSTANT:
		if (refusal->constant.names_constant)
			printf("refused at admission: %s, constant at byte "
			    "%lu\n", constant_rule_name(refusal->constant.rule),
			    (unsigned long)refusal->constant.offset);
		else
			printf("refused at admission: %s\n",
			    constant_rule_name(refusal->constant.rule));
		return;
	case SMLM_REFUSAL_ROOT_MAP:
		if (refusal->root_map.names_entry)
			printf("refused at admission: %s, map entry %lu\n",
			    root_map_rule_name(refusal->root_map.rule),
			    (unsigned long)refusal->root_map.entry);
		else
			printf("refused at admission: %s\n",
			    root_map_rule_name(refusal->root_map.rule));
		return;
	case SMLM_REFUSAL_CLASS_TABLE:
	case SMLM_REFUSAL_CLASS:
		/* The runners name the entry themselves and hand on no class. */
		break;
	}
	/* A kind admission does not give: say so, never a rule it did not. */
	printf("refused at admission: unknown refusal kind %d\n",
	    (int)refusal->kind);
}

/*
 * Whether the verifier passes the admitted code: its checks of the whole
 * image, the balance of reserved words among them, which smlmc build runs
 * on every image it keeps.  A refusal is printed; code smlmc wrote that
 * the verifier refuses is a compiler bug.
 */
static bool
verified(const char *tool, const smlm_code_t *code)
{
	smlm_breach_t breach;
	smlm_verifier_outcome_t outcome;
	size_t scratch_bytes;
	void *scratch;

	scratch_bytes = smlm_verifier_scratch_bytes(code);
	/* malloc(0) may return NULL; one more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	if (scratch == NULL)
		no_memory(tool);
	outcome = smlm_verify_code(code, scratch, scratch_bytes, &breach);
	free(scratch);
	if (outcome == SMLM_VERIFIED)
		return (true);
	if (outcome != SMLM_BREACHED) {
		/*
		 * The scratch lent is what the verifier asked for: a runner
		 * bug.
		 */
		fprintf(stderr, "%s: the verifier gave no verdict (outcome "
		    "%d)\n", tool, (int)outcome);
		exit(RUNNER_STATUS_USAGE);
	}
	if (breach.kind == SMLM_BREACH_CONSTANT)
		printf("refused at verification: %s, constant at byte %lu\n",
		    constant_rule_name(breach.constant.rule),
		    (unsigned long)breach.constant.offset);
	else
		printf("refused at verification: %s, function %lu, pc %lu\n",
		    verifier_rule_name(breach.instruction.rule),
		    (unsigned long)breach.instruction.function.raw,
		    (unsigned long)breach.instruction.pc.raw);
	return (false);
}

bool
runner_start(const char *tool, const runner_lent_t *lent,
    smlm_function_id_t entry, smlm_objects_storage_t *objects_storage,
    smlm_process_storage_t *storage, smlm_objects_t **objects,
    smlm_process_t **process)
{
	smlm_start_t request = {
		.code = lent->code,
		.stack = lent->stack,
		.entry = entry,
		.stack_words = smlm_words(RUNNER_STACK_WORDS),
		.scratch_bytes = RUNNER_SCRATCH_BYTES,
	};
	smlm_start_outcome_t started;

	if (!smlm_objects_init(objects_storage, lent->block, BLOCK_WORDS,
	    &block_layout, lent->code, &request.objects)) {
		fprintf(stderr, "%s: the object memory's layout was refused\n",
		    tool);
		exit(RUNNER_STATUS_USAGE);
	}
	*objects = request.objects;
	started = smlm_process_start(&request, storage, process);
	if (!started.started && started.objects_of_other_code) {
		/* Both name lent->code: a runner bug. */
		fprintf(stderr, "%s: the start took the object memory for "
		    "other code\n", tool);
		exit(RUNNER_STATUS_USAGE);
	}
	if (!started.started)
		printf("refused at start: %s\n",
		    class_rule_name(started.refused));
	return (started.started);
}
