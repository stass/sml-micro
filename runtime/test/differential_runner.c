/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The differential test runner: the VM side of the compiler's differential
 * test until smlm exists.  It is a stopgap of the host test build, never
 * installed or staged beside the tools.  It drives one process in
 * isolation and grows only by that process's own inputs: it calls
 * smlm_admit, smlm_verify_code, smlm_objects_init, smlm_process_start and
 * the interpreter in
 * its test modes, and nothing that crosses a process boundary (output, a
 * second process, mailboxes, timers, grants, the loader, images) until
 * smlm takes its place.
 *
 *	differential_runner FUNCTIONS CODE SHAPES CONSTANTS ROOT_MAPS ENTRY [COUNTS]
 *
 * FUNCTIONS, CODE, SHAPES, CONSTANTS and ROOT_MAPS are files holding a
 * function table, a code section, a shape section, a constant section and
 * a root-map table, as smlmc build writes them (SHAPES is empty when the
 * program has no shape, CONSTANTS when it has no constant object,
 * ROOT_MAPS when it has no root map), read by the tools' one reader of section
 * files; ENTRY is the decimal ID of the function to start.  The code is
 * admitted with its shapes, constants and root maps in the app role and
 * verified, as smlmc build verifies every image it keeps, and one process
 * starts at
 * ENTRY with STACK_WORDS words of stack, SCRATCH_BYTES of scratch, no test
 * object and a fresh object memory of HEAP_WORDS heap words, made for the
 * admitted code at every start.  It runs in every test mode of the
 * interpreter (each dispatch strategy, block fuel charging off and
 * on) under every schedule of quanta below, each from a fresh start; a
 * YIELD is resumed by the next call.  Every run must end the same way,
 * with the same returned words or fault, after the same fuel: the VM is
 * checked against itself.  Then, where the first run gave a verdict, it
 * runs once more collecting at every reservation, one step at a time,
 * under a root-map check that compares every frame's root map with the slots that
 * hold references at each collection; that run must agree with the maps
 * and end as the first did.  Every run of every mode and schedule also
 * counts the instructions it starts at each PC, and must count the same
 * as the first run.  Given COUNTS, the runner writes there, when the
 * program ends, one line "PC COUNT" in decimal for each PC of the code
 * whose instruction the first run started, in order of PC.
 * What the words mean is the harness's question;
 * this program knows no type and no value, and never reads an object: a
 * returned reference is a word like any other.
 *
 * It prints one line on standard output, and the exit status says which:
 *
 *	0  ended          "returned W... fuel F": each returned word in
 *	                  eight hexadecimal digits, first word first; or
 *	                  "faulted NAME fuel F", NAME the fault's name in
 *	                  spec/isa; F the fuel the run spent, in decimal
 *	1  disagree       "disagree: ..." naming the mode and schedule whose
 *	                  run differs from the first run, or the root map,
 *	                  PC and slot the check found wrong
 *	2  refused        "refused at admission: RULE...", "refused at
 *	                  verification: RULE..." or "refused at
 *	                  start: RULE", the rule's name in spec/image or
 *	                  spec/isa: code smlmc wrote that the runtime refuses
 *	                  is a compiler bug
 *	3  no verdict     "no verdict: fuel cap...": the first run spent
 *	                  FUEL_CAP fuel without ending, or ended within
 *	                  CAP_MARGIN of it and another run passed it
 *	4  usage          a usage error, a file that cannot be read or no
 *	                  memory; a diagnostic on standard error
 *
 * The harness (compiler/test/differential.ml) reads these statuses and
 * lines: a change to either changes it too.
 */

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "interp.h"
#include "section_file.h"
#include "shadow.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "support.h"
#include "units.h"
#include "verifier.h"

#define	TOOL	"differential_runner"

/* The exit statuses. */
enum {
	STATUS_ENDED = 0,
	STATUS_DISAGREE = 1,
	STATUS_REFUSED = 2,
	STATUS_NO_VERDICT = 3,
	STATUS_USAGE = 4,
};

/*
 * The fixed process: a stack of 64 KiB, far above the frames of the
 * generator's programs, whose recursion is bounded by a fuel argument of
 * at most 3; and a scratch of 4 KiB, the object memory's, where region
 * allocations go (a run that passes it faults RegionLimit, a resource
 * fault the harness counts as no verdict).
 */
#define	STACK_WORDS	16384u
#define	SCRATCH_BYTES	4096u

/*
 * The object memory of the process: a heap of 4 MiB, far above what the
 * generator's programs allocate, so only the checked run collects (a run
 * that fills it faults HeapLimit, a resource fault the harness counts as
 * no verdict), and the scratch of SCRATCH_BYTES.  The block starts with the null word,
 * then the heap, the scratch, the start map of each, one bit per word of
 * its space, and the collector's mark bitmap, block table and mark stack;
 * the assertion below keeps every size a whole number of words.
 */
#define	HEAP_WORDS	(UINT32_C(1) << 20)
#define	SCRATCH_WORDS	((uint32_t)(SCRATCH_BYTES / sizeof(uint32_t)))
#define	HEAP_AT		UINT32_C(1)
#define	SCRATCH_AT	(HEAP_AT + HEAP_WORDS)
#define	HEAP_MAP_AT	(SCRATCH_AT + SCRATCH_WORDS)
#define	SCRATCH_MAP_AT	(HEAP_MAP_AT + HEAP_WORDS / 32)
#define	MARK_AT		(SCRATCH_MAP_AT + SCRATCH_WORDS / 32)
#define	BLOCKS_AT	(MARK_AT + HEAP_WORDS / 32)
#define	MARK_STACK_AT	(BLOCKS_AT + HEAP_WORDS / 32)
#define	MARK_ENTRIES	UINT32_C(32)
#define	BLOCK_WORDS	(MARK_STACK_AT + 2 * MARK_ENTRIES)

static const smlm_block_layout_t block_layout = {
	.heap_at = HEAP_AT,
	.heap_words = HEAP_WORDS,
	.heap_map_at = HEAP_MAP_AT,
	.scratch_at = SCRATCH_AT,
	.scratch_words = SCRATCH_WORDS,
	.scratch_map_at = SCRATCH_MAP_AT,
	.mark_at = MARK_AT,
	.blocks_at = BLOCKS_AT,
	.mark_stack_at = MARK_STACK_AT,
	.mark_stack_entries = MARK_ENTRIES,
};

static_assert(HEAP_WORDS % 32 == 0 && SCRATCH_WORDS % 32 == 0 &&
    SCRATCH_BYTES % sizeof(uint32_t) == 0,
    "each space and start map is a whole number of words");

/*
 * The most fuel one run may spend: far above the generator's common
 * programs, low enough that a run of single steps in six modes takes a
 * few seconds at most.
 */
#define	FUEL_CAP	(UINT32_C(1) << 20)

/*
 * How near the cap a first run may end and another run still pass it
 * without a disagreement: one paid run's advance, which block charging
 * asks for whole, and one step.  A run that passes the cap when the first
 * ended below FUEL_CAP - CAP_MARGIN spent more fuel than the first: the
 * modes disagree.
 */
#define	CAP_MARGIN	((uint32_t)SMLM_ADVANCE_MAX + SMLM_ISA_MAXSTEP)

/*
 * The most fuel the checked run may spend: it also pays for a collection
 * at every reservation, which a program that allocates in a loop repeats
 * over its live objects.
 */
#define	CHECKED_FUEL_CAP	(FUEL_CAP << 6)

/*
 * The schedules: the quantum of each call.  Schedule 0 is one call of the
 * whole cap, the run every other is compared with; schedule 1 is single
 * steps; then a fixed sweep, the engine's POLL among them; then one
 * derived from the input.  A call is never given less than the fuel the
 * step its previous call left pending needs, so every schedule makes
 * progress: under single steps each call commits one step, or one paid
 * run when block charging is on.
 */
static const uint32_t	sweep[] = { FUEL_CAP, 1, 2, 3, 7, SMLM_ISA_POLL,
    100, 4096 };

#define	SWEEP_COUNT	(sizeof(sweep) / sizeof(sweep[0]))
#define	SCHEDULES	(SWEEP_COUNT + 1)

/* The schedule derived from the input: its quanta come from this state. */
typedef struct derived {
	uint32_t	state;
} derived_t;

/* How a run ended. */
typedef enum ending {
	ENDING_RETURNED = 1,
	ENDING_FAULTED,
	ENDING_HALTED,
	ENDING_CAPPED,
} ending_t;

/*
 * The end of one run: how, its payload (the count of returned words, the
 * fault or the HALT's value) and the fuel it spent.  The returned words
 * are the first words of the run's stack.
 */
typedef struct end {
	ending_t		 ending;
	uint32_t		 payload;
	uint64_t		 fuel;
} end_t;

/*
 * The five section files of the program, and the start map of its constant
 * section, which every admission writes and the admitted code borrows.
 */
typedef struct program {
	section_file_t	table;
	section_file_t	code;
	section_file_t	shapes;
	section_file_t	constants;
	section_file_t	root_maps;
	uint32_t	*starts;
	size_t		 start_words;
} program_t;

/*
 * The admitted code and its process, in one mode: the stack and the block
 * of its object memory, lent once per mode; each start clears the stack
 * and makes a fresh, empty object memory in the block.
 */
typedef struct lent {
	smlm_code_storage_t	 code_storage;
	const smlm_code_t	*code;
	smlm_advance_t		*advances;
	uint32_t		*stack;
	uint32_t		*block;
	smlm_mode_t		 mode;
} lent_t;

static bool		 admit(const program_t *program, smlm_mode_t mode,
			    lent_t *lent);
static int		 checked(const program_t *program,
			    smlm_function_id_t entry, const end_t *first,
			    const uint32_t *first_words,
			    const uint64_t *first_counts, uint64_t *counts,
			    uint32_t units);
static uint32_t		 first_difference(const uint64_t *a,
			    const uint64_t *b);
static const char	*class_rule_name(smlm_isa_class_rule_t rule);
static const char	*constant_rule_name(smlm_image_constant_rule_t rule);
static const char	*fault_name(smlm_isa_fault_t fault);
static const char	*form_rule_name(smlm_image_form_rule_t rule);
static const char	*shape_rule_name(smlm_image_shape_rule_t rule);
static uint32_t		 next_derived(derived_t *derived);
static const char	*reason_name(smlm_isa_reason_t reason);
static uint32_t		 input_hash(const program_t *program,
			    uint32_t entry);
static void		 print_end(const char *prefix, const end_t *end,
			    const uint32_t *words);
static void		 print_refusal(const smlm_refusal_t *refusal);
static const char	*root_map_rule_name(smlm_image_root_map_rule_t rule);
static int		 run(const lent_t *lent, smlm_function_id_t entry,
			    size_t schedule, uint32_t hash, end_t *end,
			    uint64_t *counts);
static bool		 write_counts(const char *path, const uint64_t *counts,
			    uint32_t units);
static bool		 same_end(const end_t *a, const uint32_t *words_a,
			    const end_t *b, const uint32_t *words_b);
static int		 runner(const program_t *program, uint32_t entry,
			    const char *counts_path);
static bool		 start(const lent_t *lent, smlm_function_id_t entry,
    smlm_objects_storage_t *objects_storage, smlm_process_storage_t *storage,
    smlm_objects_t **objects, smlm_process_t **process);
static void		 usage(void);
static bool		 verified(const smlm_code_t *code);
static const char	*verifier_rule_name(smlm_isa_verifier_rule_t rule);

#define	NAME_CASE(enumerator, name)	case enumerator: return (#name);

static const char *
fault_name(smlm_isa_fault_t fault)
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
usage(void)
{
	fputs("usage: " TOOL " FUNCTIONS CODE SHAPES CONSTANTS ROOT_MAPS "
	    "ENTRY [COUNTS]\n", stderr);
}

/*
 * FNV-1a over the three sections and the entry: the derived schedule's
 * seed.
 */
static uint32_t
input_hash(const program_t *program, uint32_t entry)
{
	const section_file_t *files[] = { &program->table, &program->code,
	    &program->shapes };
	uint32_t h = UINT32_C(2166136261);
	size_t f, i;

	for (f = 0; f < sizeof(files) / sizeof(files[0]); f++)
		for (i = 0; i < files[f]->size; i++)
			h = (h ^ files[f]->bytes[i]) * UINT32_C(16777619);
	for (i = 0; i < 4; i++)
		h = (h ^ ((entry >> (8 * i)) & 0xFF)) * UINT32_C(16777619);
	return (h);
}

/*
 * The next quantum of the derived schedule, from an xorshift generator:
 * mostly small, from 1 to 64, and one call in eight from 1 to 4096.
 */
static uint32_t
next_derived(derived_t *derived)
{
	uint32_t x = derived->state;

	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	derived->state = x;
	if (x % 8 == 0)
		return (1 + (x >> 3) % 4096);
	return (1 + (x >> 3) % 64);
}

/*
 * Admits the sections in the app role, with advances when the mode has
 * block charging, and lends a stack and the block of an object memory;
 * returns false, with the refusal printed, when admission refuses the
 * code.  Exits on no memory.
 */
static bool
admit(const program_t *program, smlm_mode_t mode, lent_t *lent)
{
	smlm_sections_t sections = {
		.table = program->table.bytes,
		.code = program->code.bytes,
		.shapes = program->shapes.bytes,
		.constants = program->constants.bytes,
		.table_bytes = program->table.size,
		.code_bytes = program->code.size,
		.shapes_bytes = program->shapes.size,
		.constants_bytes = program->constants.size,
		.root_maps = program->root_maps.bytes,
		.root_maps_bytes = program->root_maps.size,
		.starts = program->starts,
		.start_words = program->start_words,
	};
	smlm_refusal_t refusal;
	smlm_admission_outcome_t outcome;
	size_t scratch_bytes, count;
	void *scratch;

	lent->mode = mode;
	scratch_bytes = smlm_admission_scratch_bytes(program->code.size);
	count = smlm_admission_advance_count(program->code.size);
	/* malloc(0) may return NULL; one more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	lent->advances = mode.block_charging ?
	    calloc(count + 1, sizeof(*lent->advances)) : NULL;
	lent->stack = calloc(STACK_WORDS, sizeof(*lent->stack));
	lent->block = calloc(BLOCK_WORDS, sizeof(*lent->block));
	if (scratch == NULL || lent->stack == NULL || lent->block == NULL ||
	    (mode.block_charging && lent->advances == NULL)) {
		fputs(TOOL ": out of memory\n", stderr);
		exit(STATUS_USAGE);
	}
	outcome = smlm_admit(SMLM_ISA_ROLE_APP, &sections, scratch,
	    scratch_bytes, lent->advances, lent->advances == NULL ? 0 : count,
	    &lent->code_storage, &lent->code, &refusal);
	free(scratch);
	if (outcome == SMLM_ADMITTED)
		return (verified(lent->code));
	if (outcome != SMLM_REFUSED) {
		/* The memory lent is what admission asked for: a runner bug. */
		fprintf(stderr, TOOL ": admission gave no verdict (outcome "
		    "%d)\n", (int)outcome);
		exit(STATUS_USAGE);
	}
	print_refusal(&refusal);
	return (false);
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
	}
	/* A kind admission does not give: say so, never a rule it did not. */
	printf("refused at admission: unknown refusal kind %d\n",
	    (int)refusal->kind);
}

/*
 * Starts a process of lent at entry in a fresh object memory made in
 * *objects_storage, since an object memory binds to one start, with its
 * state in *storage.  False, with the refusal printed, when the start
 * refuses.
 */
static bool
start(const lent_t *lent, smlm_function_id_t entry,
    smlm_objects_storage_t *objects_storage, smlm_process_storage_t *storage,
    smlm_objects_t **objects, smlm_process_t **process)
{
	smlm_start_t request = {
		.code = lent->code,
		.object = NULL,
		.stack = lent->stack,
		.entry = entry,
		.stack_words = smlm_words(STACK_WORDS),
		.scratch_bytes = SCRATCH_BYTES,
	};
	smlm_start_outcome_t started;

	if (!smlm_objects_init(objects_storage, lent->block, BLOCK_WORDS,
	    &block_layout, lent->code, &request.objects)) {
		fputs(TOOL ": the object memory's layout was refused\n",
		    stderr);
		exit(STATUS_USAGE);
	}
	*objects = request.objects;
	started = smlm_process_start(&request, storage, process);
	if (!started.started && started.objects_of_other_code) {
		/* Both name lent->code: a runner bug. */
		fputs(TOOL ": the start took the object memory for other "
		    "code\n", stderr);
		exit(STATUS_USAGE);
	}
	if (!started.started)
		printf("refused at start: %s\n",
		    class_rule_name(started.refused));
	return (started.started);
}

/*
 * Starts the process of lent at entry and runs it under the schedule until
 * it ends or spends FUEL_CAP, writing the end to *end and the instructions
 * it starts at each PC to counts, one count for each unit of the code.
 * Returns
 * STATUS_ENDED, or STATUS_REFUSED, with the refusal printed, when the
 * start refuses the request.
 */
static int
run(const lent_t *lent, smlm_function_id_t entry, size_t schedule,
    uint32_t hash, end_t *end, uint64_t *counts)
{
	smlm_objects_storage_t objects_storage;
	smlm_process_storage_t storage;
	smlm_objects_t *objects;
	smlm_process_t *process;
	smlm_watch_t watch = { .what = TOOL, .mode = lent->mode };
	smlm_fuel_work_t work;
	smlm_pc_counts_t pc_counts;
	derived_t derived = { .state = hash == 0 ? 1 : hash };
	smlm_call_t got;
	uint64_t spent;
	uint32_t quantum, needed;

	if (!start(lent, entry, &objects_storage, &storage, &objects,
	    &process))
		return (STATUS_REFUSED);
	pc_counts = (smlm_pc_counts_t){ .counts = counts,
	    .units = smlm_code_length(lent->code).raw };
	memset(counts, 0, (size_t)pc_counts.units * sizeof(*counts));
	spent = 0;
	needed = 0;
	for (;;) {
		quantum = schedule < SWEEP_COUNT ? sweep[schedule] :
		    next_derived(&derived);
		if (quantum < needed)
			quantum = needed;
		if (quantum > FUEL_CAP - spent)
			quantum = (uint32_t)(FUEL_CAP - spent);
		got = smlm_watched_interpret(&watch, process,
		    smlm_fuel(quantum), &work, &pc_counts);
		watch.call++;
		spent += quantum - got.left.raw;
		needed = 0;
		switch (got.result) {
		case SMLM_ISA_RESULT_OUT_OF_FUEL:
			needed = got.needed.raw;
			if (needed > FUEL_CAP - spent) {
				*end = (end_t){ ENDING_CAPPED, 0, spent };
				return (STATUS_ENDED);
			}
			continue;
		case SMLM_ISA_RESULT_YIELDED:
			continue;
		case SMLM_ISA_RESULT_RETURNED:
			*end = (end_t){ ENDING_RETURNED, got.words, spent };
			return (STATUS_ENDED);
		case SMLM_ISA_RESULT_FAULTED:
			*end = (end_t){ ENDING_FAULTED, (uint32_t)got.fault,
			    spent };
			return (STATUS_ENDED);
		case SMLM_ISA_RESULT_HALTED:
			*end = (end_t){ ENDING_HALTED, got.value, spent };
			return (STATUS_ENDED);
		}
		fprintf(stderr, TOOL ": the interpreter gave result %d\n",
		    (int)got.result);
		exit(STATUS_USAGE);
	}
}

/*
 * The root-map check: the program run once more, with the switch
 * strategy and block charging off so each call commits one step, collecting at every reservation, one step at a time,
 * with every frame's root map compared with the shadow of its stack at
 * each collection.  It must find no disagreement and, where it ends within
 * FUEL_CAP, end as the first run did, with the same returned words or
 * fault; its fuel differs by the collections', and a returned reference
 * by the compaction, and neither is compared.  It must also start the
 * same instructions at each PC as the first run, first_counts, which it
 * counts into counts, both of units counts: a collection or a creation
 * spread over many steps still starts its instruction once.
 * Returns STATUS_ENDED; STATUS_DISAGREE with the disagreement printed; or
 * STATUS_NO_VERDICT, printed, when the checked run reaches CHECKED_FUEL_CAP, since
 * a check that did not finish is no pass.
 */
static int
checked(const program_t *program, smlm_function_id_t entry,
    const end_t *first, const uint32_t *first_words,
    const uint64_t *first_counts, uint64_t *counts, uint32_t units)
{
	smlm_pc_counts_t pc_counts = { .counts = counts, .units = units };
	smlm_objects_storage_t objects_storage;
	smlm_process_storage_t storage;
	smlm_shadow_report_t report;
	smlm_shadow_word_t *words;
	smlm_objects_t *objects;
	smlm_process_t *process;
	smlm_call_t got;
	lent_t lent;
	end_t end;
	uint64_t spent;
	uint32_t pc;
	int status;

	if (!admit(program, (smlm_mode_t){ .strategy = SMLM_DISPATCH_SWITCH,
	    .block_charging = false }, &lent) ||
	    !start(&lent, entry, &objects_storage, &storage, &objects,
	    &process)) {
		/* Admitted and started in every mode already: a runner bug. */
		fputs(TOOL ": the checked run was refused\n", stderr);
		exit(STATUS_USAGE);
	}
	words = calloc(STACK_WORDS, sizeof(*words));
	if (words == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		exit(STATUS_USAGE);
	}
	smlm_objects_collect_always(objects);
	memset(counts, 0, (size_t)units * sizeof(*counts));
	got = smlm_shadow_check(&(smlm_shadow_run_t){
	    .process = process, .objects = objects, .code = lent.code,
	    .stack = lent.stack, .words = words, .stack_words = STACK_WORDS,
	    .fuel_cap = CHECKED_FUEL_CAP, .pc_counts = &pc_counts }, &spent,
	    &report);
	status = STATUS_ENDED;
	/*
	 * The fuel is taken as the first run's, which same_end compares, and
	 * each returned word that the shadow marks as a reference as the
	 * first run's word: compaction moves the object it names.
	 */
	end = (end_t){ ENDING_CAPPED, 0, first->fuel };
	if (got.result == SMLM_ISA_RESULT_RETURNED)
		for (uint32_t i = 0; i < got.words && i < STACK_WORDS; i++)
			if (words[i].kind == SMLM_SHADOW_REFERENCE)
				lent.stack[i] = first_words[i];
	if (got.result == SMLM_ISA_RESULT_RETURNED)
		end = (end_t){ ENDING_RETURNED, got.words, first->fuel };
	else if (got.result == SMLM_ISA_RESULT_FAULTED)
		end = (end_t){ ENDING_FAULTED, (uint32_t)got.fault,
		    first->fuel };
	else if (got.result == SMLM_ISA_RESULT_HALTED)
		end = (end_t){ ENDING_HALTED, got.value, first->fuel };
	if (report.finding != SMLM_SHADOW_AGREES) {
		fputs("disagree: collecting at every reservation, ", stdout);
		smlm_shadow_print(stdout, &report);
		putchar('\n');
		status = STATUS_DISAGREE;
	} else if (end.ending == ENDING_CAPPED) {
		puts("no verdict: fuel cap of the checked run");
		status = STATUS_NO_VERDICT;
	} else if (!same_end(first, first_words, &end, lent.stack)) {
		fputs("disagree: collecting at every reservation: ", stdout);
		print_end("", &end, lent.stack);
		print_end("; first: ", first, first_words);
		putchar('\n');
		status = STATUS_DISAGREE;
	} else if (memcmp(counts, first_counts,
	    (size_t)units * sizeof(*counts)) != 0) {
		pc = first_difference(counts, first_counts);
		printf("disagree: collecting at every reservation: "
		    "instructions started at pc %lu %llu; first: %llu\n",
		    (unsigned long)pc, (unsigned long long)counts[pc],
		    (unsigned long long)first_counts[pc]);
		status = STATUS_DISAGREE;
	}
	free(words);
	free(lent.advances);
	free(lent.stack);
	free(lent.block);
	return (status);
}

/* The first PC at which counts a and b, known to differ, differ. */
static uint32_t
first_difference(const uint64_t *a, const uint64_t *b)
{
	uint32_t pc;

	for (pc = 0; a[pc] == b[pc]; pc++)
		continue;
	return (pc);
}

/* The same ending, payload and fuel, and the same returned words. */
static bool
same_end(const end_t *a, const uint32_t *words_a, const end_t *b,
    const uint32_t *words_b)
{
	if (a->ending != b->ending || a->payload != b->payload ||
	    a->fuel != b->fuel)
		return (false);
	return (a->ending != ENDING_RETURNED ||
	    memcmp(words_a, words_b, (size_t)a->payload *
	    sizeof(*words_a)) == 0);
}

static void
print_end(const char *prefix, const end_t *end, const uint32_t *words)
{
	uint32_t i;

	fputs(prefix, stdout);
	switch (end->ending) {
	case ENDING_RETURNED:
		fputs("returned", stdout);
		for (i = 0; i < end->payload; i++)
			printf(" %08lx", (unsigned long)words[i]);
		break;
	case ENDING_FAULTED:
		printf("faulted %s",
		    fault_name((smlm_isa_fault_t)end->payload));
		break;
	case ENDING_HALTED:
		printf("halted %08lx", (unsigned long)end->payload);
		break;
	case ENDING_CAPPED:
		fputs("capped", stdout);
		break;
	}
	printf(" fuel %llu", (unsigned long long)end->fuel);
}

/*
 * Runs every mode under every schedule and compares each end, and the
 * instructions it starts at each PC, with the first run's; then the
 * checked run.  When all agree, writes the first run's counts to
 * counts_path, unless it is NULL.  Returns the exit status, its line
 * printed.
 */
static int
runner(const program_t *program, uint32_t entry, const char *counts_path)
{
	lent_t lent;
	end_t first = { .ending = ENDING_CAPPED }, end;
	uint64_t *first_counts = NULL, *counts = NULL;
	uint32_t *first_words, hash, pc, units = 0;
	size_t m, s;
	bool capped;
	int status;

	hash = input_hash(program, entry);
	first_words = calloc(STACK_WORDS, sizeof(*first_words));
	if (first_words == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		return (STATUS_USAGE);
	}
	capped = false;
	status = STATUS_ENDED;
	for (m = 0; m < SMLM_MODES && status == STATUS_ENDED; m++) {
		if (!admit(program, smlm_mode_number(m), &lent))
			status = STATUS_REFUSED;
		else if (m == 0) {
			units = smlm_code_length(lent.code).raw;
			/* calloc(0, ...) may return NULL; one more costs nothing. */
			first_counts = calloc((size_t)units + 1,
			    sizeof(*first_counts));
			counts = calloc((size_t)units + 1, sizeof(*counts));
			if (first_counts == NULL || counts == NULL) {
				fputs(TOOL ": out of memory\n", stderr);
				status = STATUS_USAGE;
			}
		}
		for (s = 0; s < SCHEDULES && status == STATUS_ENDED; s++) {
			status = run(&lent, smlm_function_id(entry), s, hash,
			    &end, m == 0 && s == 0 ? first_counts : counts);
			if (status != STATUS_ENDED)
				break;
#ifdef SMLM_DIFFERENTIAL_SEED_DISAGREE
			/* The seeded fault: the last mode spends one more. */
			if (m == SMLM_MODES - 1)
				end.fuel++;
#endif
			if (m == 0 && s == 0) {
				first = end;
				capped = end.ending == ENDING_CAPPED;
				if (end.ending == ENDING_RETURNED)
					memcpy(first_words, lent.stack,
					    (size_t)end.payload *
					    sizeof(*first_words));
			} else if (capped) {
				/* The first run gave no verdict to compare. */
			} else if (end.ending == ENDING_CAPPED &&
			    first.fuel > FUEL_CAP - CAP_MARGIN) {
				/*
				 * The first run ended so near the cap that a
				 * paid run's advance could pass it: no verdict.
				 */
				capped = true;
			} else if (!same_end(&first, first_words, &end,
			    lent.stack)) {
				printf("disagree: %s, block charging %s, "
				    "schedule %zu: ",
				    smlm_strategy_name(lent.mode.strategy),
				    lent.mode.block_charging ? "on" : "off",
				    s);
				print_end("", &end, lent.stack);
				print_end("; first: ", &first, first_words);
				putchar('\n');
				status = STATUS_DISAGREE;
			} else if (memcmp(counts, first_counts,
			    (size_t)units * sizeof(*counts)) != 0) {
				pc = first_difference(counts, first_counts);
				printf("disagree: %s, block charging %s, "
				    "schedule %zu: instructions started at pc %lu "
				    "%llu; first: %llu\n",
				    smlm_strategy_name(lent.mode.strategy),
				    lent.mode.block_charging ? "on" : "off", s,
				    (unsigned long)pc,
				    (unsigned long long)counts[pc],
				    (unsigned long long)first_counts[pc]);
				status = STATUS_DISAGREE;
			}
		}
		free(lent.advances);
		free(lent.stack);
		free(lent.block);
	}
	if (status == STATUS_ENDED && !capped)
		status = checked(program, smlm_function_id(entry), &first,
		    first_words, first_counts, counts, units);
	if (status == STATUS_ENDED && capped) {
		puts("no verdict: fuel cap");
		status = STATUS_NO_VERDICT;
	} else if (status == STATUS_ENDED) {
		if (counts_path != NULL &&
		    !write_counts(counts_path, first_counts, units))
			status = STATUS_USAGE;
		else {
			print_end("", &first, first_words);
			putchar('\n');
		}
	}
	free(first_words);
	free(first_counts);
	free(counts);
	return (status);
}

int
main(int argc, char *argv[])
{
	program_t program = { .table = { .bytes = NULL },
	    .code = { .bytes = NULL }, .shapes = { .bytes = NULL },
	    .constants = { .bytes = NULL }, .root_maps = { .bytes = NULL },
	    .starts = NULL };
	size_t table_cap, code_cap, shapes_cap, constants_cap, maps_cap;
	unsigned long entry;
	char *rest;
	int status;

	if (argc != 7 && argc != 8) {
		usage();
		return (STATUS_USAGE);
	}
	errno = 0;
	entry = strtoul(argv[6], &rest, 10);
	if (argv[6][0] < '0' || argv[6][0] > '9' || *rest != '\0' ||
	    errno != 0 || entry > UINT32_MAX) {
		fputs(TOOL ": ENTRY is no function ID: ", stderr);
		put_untrusted(stderr, (untrusted_text_t){ argv[6] });
		fputc('\n', stderr);
		usage();
		return (STATUS_USAGE);
	}
	/*
	 * The shapes', the constants' and the root maps' cap is the image's: one byte past a
	 * whole number of words, so a longer file, read as its first cap
	 * bytes, is no whole number of words and admission refuses it by its
	 * own rule.
	 */
	if (!section_caps(TOOL, &table_cap, &code_cap) ||
	    !image_cap(TOOL, &shapes_cap) || !image_cap(TOOL, &constants_cap) ||
	    !image_cap(TOOL, &maps_cap))
		return (STATUS_USAGE);

	status = STATUS_USAGE;
	if (section_read(TOOL, (untrusted_text_t){ argv[1] }, table_cap,
	    &program.table) &&
	    section_read(TOOL, (untrusted_text_t){ argv[2] }, code_cap,
	    &program.code) &&
	    section_read(TOOL, (untrusted_text_t){ argv[3] }, shapes_cap,
	    &program.shapes) &&
	    section_read(TOOL, (untrusted_text_t){ argv[4] }, constants_cap,
	    &program.constants) &&
	    section_read(TOOL, (untrusted_text_t){ argv[5] }, maps_cap,
	    &program.root_maps)) {
		program.start_words =
		    smlm_admission_start_words(program.constants.size);
		/* calloc(0, ...) may return NULL; one more costs nothing. */
		program.starts = calloc(program.start_words + 1,
		    sizeof(*program.starts));
		if (program.starts == NULL)
			fputs(TOOL ": out of memory\n", stderr);
		else
			status = runner(&program, (uint32_t)entry,
			    argc == 8 ? argv[7] : NULL);
	}
	free(program.table.bytes);
	free(program.code.bytes);
	free(program.shapes.bytes);
	free(program.constants.bytes);
	free(program.root_maps.bytes);
	free(program.starts);

	/* A line that did not reach its stream is no verdict. */
	if (fflush(stdout) != 0 || ferror(stdout)) {
		fputs(TOOL ": cannot write the result\n", stderr);
		return (STATUS_USAGE);
	}
	return (status);
}

/*
 * Whether the verifier passes the admitted code: its checks of the whole
 * image, the balance of reserved words among them, which smlmc build runs
 * on every image it keeps.  A refusal is printed; code smlmc wrote that
 * the verifier refuses is a compiler bug.
 */
static bool
verified(const smlm_code_t *code)
{
	smlm_breach_t breach;
	smlm_verifier_outcome_t outcome;
	size_t scratch_bytes;
	void *scratch;

	scratch_bytes = smlm_verifier_scratch_bytes(code);
	/* malloc(0) may return NULL; one more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	if (scratch == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		exit(STATUS_USAGE);
	}
	outcome = smlm_verify_code(code, scratch, scratch_bytes, &breach);
	free(scratch);
	if (outcome == SMLM_VERIFIED)
		return (true);
	if (outcome != SMLM_BREACHED) {
		/* The scratch lent is what the verifier asked for: a runner bug. */
		fprintf(stderr, TOOL ": the verifier gave no verdict (outcome "
		    "%d)\n", (int)outcome);
		exit(STATUS_USAGE);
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

/*
 * Writes "PC COUNT" for each PC whose count is not zero to the file at
 * path.  Returns false, with a diagnostic, when it cannot.
 */
static bool
write_counts(const char *path, const uint64_t *counts, uint32_t units)
{
	FILE *out;
	uint32_t pc;
	bool written;

	out = fopen(path, "w");
	if (out == NULL) {
		fputs(TOOL ": cannot write COUNTS: ", stderr);
		put_untrusted(stderr, (untrusted_text_t){ path });
		fputc('\n', stderr);
		return (false);
	}
	for (pc = 0; pc < units; pc++)
		if (counts[pc] != 0)
			fprintf(out, "%lu %llu\n", (unsigned long)pc,
			    (unsigned long long)counts[pc]);
	written = !ferror(out);
	if (fclose(out) != 0 || !written) {
		fputs(TOOL ": cannot write COUNTS\n", stderr);
		return (false);
	}
	return (true);
}
