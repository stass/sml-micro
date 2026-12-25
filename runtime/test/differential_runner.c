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
 * the interpreter under each dispatch strategy, and nothing that crosses a
 * process boundary (output, a second process, mailboxes, timers, grants, the
 * loader, images) until smlm takes its place.
 *
 *	differential_runner [-s WORDS] [-w BYTES] FUNCTIONS CODE SHAPES CONSTANTS
 *	    ROOT_MAPS ENTRY [COUNTS]
 *
 * FUNCTIONS, CODE, SHAPES, CONSTANTS and ROOT_MAPS are files holding a
 * function table, a code section, a shape section, a constant section and
 * a root-map table, as smlmc build writes them (SHAPES is empty when the
 * program has no shape, CONSTANTS when it has no constant object,
 * ROOT_MAPS when it has no root map), read by the tools' one reader of section
 * files; ENTRY is the decimal ID of the function to start.  The code is
 * admitted with its shapes, constants and root maps in the app role and
 * verified, as smlmc build verifies every image it keeps, and one process
 * starts at ENTRY on the fixed stack, scratch and object memory of
 * runner_start.h, the object memory made fresh for the admitted code at
 * every start.  The stack and the heap are far
 * above what the generator's programs use, so only the checked run below
 * collects; a run that passes the heap or the scratch faults HeapLimit or
 * RegionLimit, a resource fault the harness counts as no verdict.  It runs
 * under every dispatch strategy of the interpreter and every schedule of
 * quanta below, each from a fresh start; a YIELD is resumed by the next
 * call.  Every run must end the same way, with the same returned words or
 * fault, after the same fuel: the VM is checked against itself.  Then, where
 * the first run gave a verdict, it runs once more collecting at every
 * reservation, one step at a time, under a root-map check that compares
 * every frame's root map with the slots that hold references at each
 * collection; that run must agree with the maps and end as the first did.
 * Every run of every strategy and schedule also counts the instructions it
 * starts at each PC, and must count the same as the first run, and make the
 * same window loads, owner resolutions and range tests as it, which the
 * interpreter counts at each call and the run
 * sums over its calls.  Given COUNTS, the runner writes there, when the
 * program ends, one line "PC COUNT" in decimal for each PC of the code
 * whose instruction the first run started, in order of PC.
 * Given -s, each run's process has a stack of WORDS words, and a program that
 * needs more faults with StackLimit.
 * Given -w, each run's process has a writer open over a block of BYTES bytes,
 * its number in the first two slots of ENTRY's frame, where a function takes
 * the writer that is its argument.  The block is filled with UNWRITTEN before
 * each run, and the runs must agree in its bytes and in the count of the
 * writer; bytes written beside the block are a disagreement too.
 * What the words mean is the harness's question;
 * this program knows no type and no value, and never reads an object: a
 * returned reference is a word like any other.
 *
 * It prints one line on standard output, and the exit status says which:
 *
 *	0  ended          "returned W... fuel F loads L resolutions R tests
 *	                  T": each returned word in eight hexadecimal
 *	                  digits, first word first; or "faulted NAME fuel F
 *	                  loads L resolutions R tests T at PC...", NAME the fault's
 *	                  name in spec/isa; F the fuel the run spent, L, R
 *	                  and T the window loads, owner resolutions and
 *	                  range tests it made, each in decimal
 *	                  With -w the line ends in "block COUNT BYTES": the
 *	                  writer's count in decimal, then every byte of the
 *	                  block in two hexadecimal digits, "-" for none
 *	1  disagree       "disagree: ..." naming the strategy and schedule
 *	                  whose run differs from the first run, or the root map,
 *	                  PC and slot the check found wrong
 *	2  refused        "refused at admission: RULE...", "refused at
 *	                  verification: RULE..." or "refused at
 *	                  start: RULE", the rule's name in spec/image or
 *	                  spec/isa: code smlmc wrote that the runtime refuses
 *	                  is a compiler bug
 *	3  no verdict     "no verdict: fuel cap...": every run was left with a
 *	                  step that costs more than is left of its cap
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
#include "frame.h"
#include "interp.h"
#include "least_quotas.h"
#include "object.h"
#include "runner_start.h"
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
	STATUS_USAGE = RUNNER_STATUS_USAGE,
};

/*
 * The most fuel one run may spend: far above the generator's common
 * programs, low enough that a run of single steps under every
 * strategy takes a few seconds at most.
 */
#define	FUEL_CAP	(UINT32_C(1) << 20)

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
 * progress: under single steps each call commits one step.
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

/* The window work of one run: the sum of its calls' (src/interp.h). */
typedef struct window_work {
	uint64_t		 loads;
	uint64_t		 resolutions;
	uint64_t		 tests;
} window_work_t;

/*
 * The frames of a fault, innermost first: the PC of the step that faulted,
 * then the PC each frame below it continues at.  At most STOP_FRAMES; more
 * says that deeper ones were left out.
 */
#define	STOP_FRAMES	32

typedef struct stop {
	uint32_t	pcs[STOP_FRAMES];
	uint32_t	count;
	bool		more;
} stop_t;

/*
 * The end of one run: how, its payload (the count of returned words, the
 * fault or the HALT's value), the fuel it spent, its window work and, of a
 * fault, its frames.  The
 * returned words are the first words of the run's stack.
 */
typedef struct end {
	ending_t		 ending;
	uint32_t		 payload;
	uint64_t		 fuel;
	window_work_t		 window;
	stop_t			 stop;
} end_t;

/*
 * The block that a run's writer is open over, between two margins, and the
 * count of its writer when the run ended.
 */
#define	BLOCK_BYTES_MAX	(UINT32_C(1) << 16)
#define	MARGIN		8
#define	UNWRITTEN	0xA5

typedef struct block {
	smlm_held_t	 device;	/* whose driver lends the block */
	uint8_t		*storage;	/* MARGIN, capacity and MARGIN bytes */
	uint32_t	 capacity;
	uint32_t	 count;
	uint64_t	 number;
} block_t;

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

static bool		 admit(const program_t *program,
			    runner_lent_t *lent);
static bool		 block_make(block_t *block, uint32_t capacity);
static int		 checked(const runner_lent_t *lent, block_t *block,
			    smlm_function_id_t entry,
			    const block_t *first_block, const end_t *first,
			    const uint32_t *first_words,
			    const uint64_t *first_counts, uint64_t *counts,
			    uint32_t units);
static void		 closed(const smlm_objects_t *objects, block_t *block);
static bool		 decimal(const char *text, uint32_t *value);
static void		 drive(const runner_lent_t *lent,
			    smlm_process_t *process, smlm_watch_t *watch,
			    size_t schedule, uint32_t hash,
			    smlm_pc_counts_t *pc_counts, end_t *end);
static uint32_t		 first_difference(const uint64_t *a,
			    const uint64_t *b);
static uint32_t		 next_derived(derived_t *derived);
static stop_t		 frames_of(const smlm_process_t *process,
			    const uint32_t *stack);
static uint32_t		 input_hash(const program_t *program,
			    uint32_t entry);
static void		 lend(smlm_objects_t *objects, block_t *block,
			    uint32_t *stack);
static bool		 margins_kept(const block_t *block);
static void		 print_block(const block_t *block);
static void		 print_end(const char *prefix, const end_t *end,
			    const uint32_t *words);
static int		 run(const runner_lent_t *lent, block_t *block,
			    smlm_function_id_t entry, smlm_dispatch_t strategy,
			    size_t schedule, uint32_t hash, end_t *end,
			    uint64_t *counts);
static bool		 write_counts(const char *path, const uint64_t *counts,
			    uint32_t units);
static bool		 same_end(const end_t *a, const uint32_t *words_a,
			    const end_t *b, const uint32_t *words_b);
static bool		 same_block(const block_t *a, const block_t *b);
static int		 runner(const program_t *program, uint32_t entry,
			    uint32_t stack_words, const uint32_t *capacity,
			    const char *counts_path);
static void		 usage(void);

static void
usage(void)
{
	fputs("usage: " TOOL " [-s WORDS] [-w BYTES] FUNCTIONS CODE SHAPES "
	    "CONSTANTS ROOT_MAPS ENTRY [COUNTS]\n", stderr);
}

/* Whether text is a number in decimal digits that *value holds. */
static bool
decimal(const char *text, uint32_t *value)
{
	unsigned long number;
	char *rest;

	errno = 0;
	number = strtoul(text, &rest, 10);
	if (text[0] < '0' || text[0] > '9' || *rest != '\0' || errno != 0 ||
	    number > UINT32_MAX)
		return (false);
	*value = (uint32_t)number;
	return (true);
}

/* A block of capacity bytes, nothing written; false where no memory is left. */
static bool
block_make(block_t *block, uint32_t capacity)
{
	*block = (block_t){ .capacity = capacity,
	    .storage = malloc((size_t)capacity + 2 * MARGIN) };
	if (block->storage == NULL)
		return (false);
	memset(block->storage, UNWRITTEN, (size_t)capacity + 2 * MARGIN);
	return (true);
}

/*
 * Opens a writer over block for the process of objects, which has started on
 * stack and run no step, and gives it to the entry as its argument.
 */
static void
lend(smlm_objects_t *objects, block_t *block, uint32_t *stack)
{
	memset(block->storage, UNWRITTEN, (size_t)block->capacity + 2 * MARGIN);
	block->device = (smlm_held_t){ .lent = {
	    .room = block->storage + MARGIN, .length = block->capacity } };
	smlm_objects_devices(objects, &block->device);
	if (smlm_scope_ready(objects, SMLM_SCOPE_WRITER) != SMLM_REGION_DONE) {
		fputs(TOOL ": the writer was refused\n", stderr);
		exit(STATUS_USAGE);
	}
	block->number = smlm_writer_open(objects, 0);
	stack[0] = (uint32_t)block->number;
	stack[1] = (uint32_t)(block->number >> 32);
}

/* The run on block has ended: takes the count of its writer. */
static void
closed(const smlm_objects_t *objects, block_t *block)
{
	if (!smlm_writer_count(objects, block->number, &block->count)) {
		fputs(TOOL ": the writer is not open\n", stderr);
		exit(STATUS_USAGE);
	}
}

/* Whether the bytes beside block are as they were filled. */
static bool
margins_kept(const block_t *block)
{
	uint32_t i;

	for (i = 0; i < MARGIN; i++)
		if (block->storage[i] != UNWRITTEN ||
		    block->storage[MARGIN + block->capacity + i] != UNWRITTEN)
			return (false);
	return (true);
}

/*
 * Whether two runs left the same count and the same bytes in their blocks and
 * beside them.
 */
static bool
same_block(const block_t *a, const block_t *b)
{
	return (a->count == b->count && memcmp(a->storage, b->storage,
	    (size_t)a->capacity + 2 * MARGIN) == 0);
}

static void
print_block(const block_t *block)
{
	uint32_t i;

	printf(" block %lu ", (unsigned long)block->count);
	if (block->capacity == 0)
		fputs("-", stdout);
	for (i = 0; i < block->capacity; i++)
		printf("%02x", block->storage[MARGIN + i]);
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

/* Admits the sections and lends their process's memory (runner_admit). */
static bool
admit(const program_t *program, runner_lent_t *lent)
{
	smlm_sections_t sections = {
		.quotas = smlm_least_quotas,
		.quotas_bytes = sizeof(smlm_least_quotas),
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

	return (runner_admit(TOOL, &sections, lent));
}

/*
 * Starts the process of lent at entry, with a writer open over block unless it
 * is NULL, and runs it with strategy under the schedule until it ends or its
 * pending step costs more than is left of FUEL_CAP, writing the end, with the window work of all its calls, to *end
 * and the instructions it starts at each PC to counts, one count for each
 * unit of the code.  Every step is paid by its own price, so runs that make
 * the same steps end, or stop short of the cap, at the same fuel whatever
 * their calls.  Returns STATUS_ENDED, or STATUS_REFUSED, with the refusal
 * printed, when the start refuses the request.
 */
static int
run(const runner_lent_t *lent, block_t *block, smlm_function_id_t entry,
    smlm_dispatch_t strategy, size_t schedule, uint32_t hash, end_t *end,
    uint64_t *counts)
{
	smlm_objects_storage_t objects_storage;
	smlm_process_storage_t storage;
	smlm_objects_t *objects;
	smlm_process_t *process;
	smlm_watch_t watch = { .what = TOOL, .strategy = strategy };
	smlm_pc_counts_t pc_counts;

	if (!runner_start(TOOL, lent, entry, &objects_storage,
	    &storage, &objects, &process))
		return (STATUS_REFUSED);
	pc_counts = (smlm_pc_counts_t){ .counts = counts,
	    .units = smlm_code_length(lent->code).raw };
	memset(counts, 0, (size_t)pc_counts.units * sizeof(*counts));
	if (block != NULL)
		lend(objects, block, lent->stack);
	drive(lent, process, &watch, schedule, hash, &pc_counts, end);
	if (block != NULL)
		closed(objects, block);
	return (STATUS_ENDED);
}

/* The calls of run() on the process it started. */
static void
drive(const runner_lent_t *lent, smlm_process_t *process, smlm_watch_t *watch,
    size_t schedule, uint32_t hash, smlm_pc_counts_t *pc_counts, end_t *end)
{
	derived_t derived = { .state = hash == 0 ? 1 : hash };
	window_work_t window = { 0 };
	smlm_call_work_t work;
	smlm_call_t got;
	uint64_t spent;
	uint32_t quantum, needed;

	spent = 0;
#ifdef SMLM_DIFFERENTIAL_SEED_DISAGREE
	/* The seeded fault: the last strategy begins with one fuel spent. */
	if (watch->strategy == smlm_strategies[SMLM_STRATEGIES - 1])
		spent = 1;
#endif
	needed = 0;
	for (;;) {
		quantum = schedule < SWEEP_COUNT ? sweep[schedule] :
		    next_derived(&derived);
		if (quantum < needed)
			quantum = needed;
		if (quantum > FUEL_CAP - spent)
			quantum = (uint32_t)(FUEL_CAP - spent);
		got = smlm_watched_interpret(watch, process,
		    smlm_fuel(quantum), &work, pc_counts);
		watch->call++;
		spent += quantum - got.left.raw;
		window.loads += work.window_loads;
		window.resolutions += work.owner_resolutions;
		window.tests += work.range_tests;
		needed = 0;
		switch (got.result) {
		case SMLM_ISA_RESULT_OUT_OF_FUEL:
			needed = got.needed.raw;
			if (needed > FUEL_CAP - spent) {
				*end = (end_t){ ENDING_CAPPED, 0, spent,
				    window, { 0 } };
				return;
			}
			continue;
		case SMLM_ISA_RESULT_YIELDED:
			continue;
		case SMLM_ISA_RESULT_WAITING:	/* the process is alone */
		case SMLM_ISA_RESULT_STOPPED:	/* no flag stops these calls */
			break;
		case SMLM_ISA_RESULT_RETURNED:
			*end = (end_t){ ENDING_RETURNED, got.words, spent,
			    window, { 0 } };
			return;
		case SMLM_ISA_RESULT_FAULTED:
			*end = (end_t){ ENDING_FAULTED, (uint32_t)got.fault,
			    spent, window,
			    frames_of(process, lent->stack) };
			return;
		case SMLM_ISA_RESULT_HALTED:
			*end = (end_t){ ENDING_HALTED, got.value, spent,
			    window, { 0 } };
			return;
		}
		fprintf(stderr, TOOL ": the interpreter gave result %d\n",
		    (int)got.result);
		exit(STATUS_USAGE);
	}
}

/*
 * The root-map check: the program run once more, with the switch
 * strategy, collecting at every reservation, one step at a time,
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
checked(const runner_lent_t *lent, block_t *block, smlm_function_id_t entry,
    const block_t *first_block, const end_t *first, const uint32_t *first_words,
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
	end_t end;
	uint64_t spent;
	uint32_t pc;
	int status;

	if (!runner_start(TOOL, lent, entry, &objects_storage, &storage,
	    &objects, &process)) {
		/* Started under every strategy already: a runner bug. */
		fputs(TOOL ": the checked run was refused\n", stderr);
		exit(STATUS_USAGE);
	}
	words = calloc(RUNNER_STACK_WORDS, sizeof(*words));
	if (words == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		exit(STATUS_USAGE);
	}
	smlm_objects_collect_always(objects);
	if (block != NULL)
		lend(objects, block, lent->stack);
	memset(counts, 0, (size_t)units * sizeof(*counts));
	got = smlm_shadow_check(&(smlm_shadow_run_t){
	    .process = process, .objects = objects, .code = lent->code,
	    .stack = lent->stack, .words = words,
	    .stack_words = lent->stack_words,
	    .fuel_cap = CHECKED_FUEL_CAP, .pc_counts = &pc_counts }, &spent,
	    &report);
	if (block != NULL)
		closed(objects, block);
	status = STATUS_ENDED;
	/*
	 * The fuel and the window work are taken as the first run's, so
	 * same_end does not compare them (the shadow check reports no work), and
	 * each returned word that the shadow marks as a reference as the
	 * first run's word: compaction moves the object it names.
	 */
	end = (end_t){ ENDING_CAPPED, 0, first->fuel, first->window, { 0 } };
	if (got.result == SMLM_ISA_RESULT_RETURNED)
		for (uint32_t i = 0; i < got.words && i < RUNNER_STACK_WORDS;
		    i++)
			if (words[i].kind == SMLM_SHADOW_REFERENCE)
				lent->stack[i] = first_words[i];
	if (got.result == SMLM_ISA_RESULT_RETURNED)
		end = (end_t){ ENDING_RETURNED, got.words, first->fuel,
		    first->window, { 0 } };
	else if (got.result == SMLM_ISA_RESULT_FAULTED)
		end = (end_t){ ENDING_FAULTED, (uint32_t)got.fault,
		    first->fuel, first->window, { 0 } };
	else if (got.result == SMLM_ISA_RESULT_HALTED)
		end = (end_t){ ENDING_HALTED, got.value, first->fuel,
		    first->window, { 0 } };
	if (report.finding != SMLM_SHADOW_AGREES) {
		fputs("disagree: collecting at every reservation, ", stdout);
		smlm_shadow_print(stdout, &report);
		putchar('\n');
		status = STATUS_DISAGREE;
	} else if (end.ending == ENDING_CAPPED) {
		puts("no verdict: fuel cap of the checked run");
		status = STATUS_NO_VERDICT;
	} else if (!same_end(first, first_words, &end, lent->stack)) {
		fputs("disagree: collecting at every reservation: ", stdout);
		print_end("", &end, lent->stack);
		print_end("; first: ", first, first_words);
		putchar('\n');
		status = STATUS_DISAGREE;
	} else if (block != NULL && !same_block(block, first_block)) {
		fputs("disagree: collecting at every reservation:", stdout);
		print_block(block);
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

/*
 * The same ending, payload, fuel and window work, and the same returned
 * words.
 */
static bool
same_end(const end_t *a, const uint32_t *words_a, const end_t *b,
    const uint32_t *words_b)
{
	if (a->ending != b->ending || a->payload != b->payload ||
	    a->fuel != b->fuel || a->window.loads != b->window.loads ||
	    a->window.resolutions != b->window.resolutions ||
	    a->window.tests != b->window.tests)
		return (false);
	return (a->ending != ENDING_RETURNED ||
	    memcmp(words_a, words_b, (size_t)a->payload *
	    sizeof(*words_a)) == 0);
}

/*
 * The frames of process, which faulted, on its stack, up to a record that
 * lies outside the stack or names a frame that does.
 */
static stop_t
frames_of(const smlm_process_t *process, const uint32_t *stack)
{
	smlm_frame_record_t record;
	stop_t stop = { 0 };
	uint32_t base;

	stop.pcs[stop.count++] = smlm_process_pc(process).raw;
	base = smlm_process_base(process).raw;
	while (base != 0) {
		if (stop.count == STOP_FRAMES) {
			stop.more = true;
			break;
		}
		if (base > RUNNER_STACK_WORDS)
			break;
		record = smlm_frame_record_read(stack[base - 1]);
		if (record.slot >= base)
			break;
		stop.pcs[stop.count++] = record.pc;
		base -= 1 + record.slot;
	}
	return (stop);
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
		    runner_fault_name((smlm_isa_fault_t)end->payload));
		break;
	case ENDING_HALTED:
		printf("halted %08lx", (unsigned long)end->payload);
		break;
	case ENDING_CAPPED:
		fputs("capped", stdout);
		break;
	}
	printf(" fuel %llu loads %llu resolutions %llu tests %llu",
	    (unsigned long long)end->fuel,
	    (unsigned long long)end->window.loads,
	    (unsigned long long)end->window.resolutions,
	    (unsigned long long)end->window.tests);
	if (end->ending != ENDING_FAULTED)
		return;
	fputs(" at", stdout);
	for (i = 0; i < end->stop.count; i++)
		printf(" %lu", (unsigned long)end->stop.pcs[i]);
	if (end->stop.more)
		fputs(" more", stdout);
}

/*
 * Runs every strategy under every schedule and compares each end, one at
 * the cap included, the instructions it starts at each PC and what it leaves
 * in the block with the first run's; then the checked run, where the first run
 * ended.  When all agree, writes the first run's counts to counts_path, unless it is NULL.
 * Each run has a stack of stack_words words and
 * a writer over a block of *capacity bytes, unless that is NULL.
 * Returns the exit status, its line printed.
 */
static int
runner(const program_t *program, uint32_t entry, uint32_t stack_words,
    const uint32_t *capacity, const char *counts_path)
{
	/* The first run writes to first_block and every later one to block. */
	block_t first_block = { .storage = NULL }, block = { .storage = NULL };
	block_t *lent_block;
	runner_lent_t lent;
	end_t first = { .ending = ENDING_CAPPED }, end;
	uint64_t *first_counts, *counts;
	uint32_t *first_words, hash, pc, units;
	smlm_dispatch_t strategy;
	size_t i, s;
	int status;

	if (!admit(program, &lent))
		return (STATUS_REFUSED);
	lent.stack_words = stack_words;
	hash = input_hash(program, entry);
	units = smlm_code_length(lent.code).raw;
	first_words = calloc(RUNNER_STACK_WORDS, sizeof(*first_words));
	/* calloc(0, ...) may return NULL; one more costs nothing. */
	first_counts = calloc((size_t)units + 1, sizeof(*first_counts));
	counts = calloc((size_t)units + 1, sizeof(*counts));
	status = STATUS_ENDED;
	if (first_words == NULL || first_counts == NULL || counts == NULL ||
	    (capacity != NULL && (!block_make(&first_block, *capacity) ||
	    !block_make(&block, *capacity)))) {
		fputs(TOOL ": out of memory\n", stderr);
		status = STATUS_USAGE;
	}
	for (i = 0; i < SMLM_STRATEGIES * SCHEDULES && status == STATUS_ENDED;
	    i++) {
		strategy = smlm_strategies[i / SCHEDULES];
		s = i % SCHEDULES;
		lent_block = i == 0 ? &first_block : &block;
		status = run(&lent, capacity == NULL ? NULL : lent_block,
		    smlm_function_id(entry), strategy, s, hash, &end,
		    i == 0 ? first_counts : counts);
		if (status != STATUS_ENDED)
			break;
		if (i == 0) {
			first = end;
			if (end.ending == ENDING_RETURNED)
				memcpy(first_words, lent.stack,
				    (size_t)end.payload * sizeof(*first_words));
			if (capacity != NULL && !margins_kept(&first_block)) {
				puts("disagree: bytes written beside the block");
				status = STATUS_DISAGREE;
			}
		} else if (!same_end(&first, first_words, &end, lent.stack)) {
			printf("disagree: %s, schedule %zu: ",
			    smlm_strategy_name(strategy), s);
			print_end("", &end, lent.stack);
			print_end("; first: ", &first, first_words);
			putchar('\n');
			status = STATUS_DISAGREE;
		} else if (capacity != NULL && !same_block(&block, &first_block)) {
			printf("disagree: %s, schedule %zu:",
			    smlm_strategy_name(strategy), s);
			print_block(&block);
			fputs("; first:", stdout);
			print_block(&first_block);
			putchar('\n');
			status = STATUS_DISAGREE;
		} else if (memcmp(counts, first_counts,
		    (size_t)units * sizeof(*counts)) != 0) {
			pc = first_difference(counts, first_counts);
			printf("disagree: %s, schedule %zu: instructions "
			    "started at pc %lu %llu; first: %llu\n",
			    smlm_strategy_name(strategy), s,
			    (unsigned long)pc, (unsigned long long)counts[pc],
			    (unsigned long long)first_counts[pc]);
			status = STATUS_DISAGREE;
		}
	}
	if (status == STATUS_ENDED && first.ending == ENDING_CAPPED) {
		puts("no verdict: fuel cap");
		status = STATUS_NO_VERDICT;
	} else if (status == STATUS_ENDED)
		status = checked(&lent, capacity == NULL ? NULL : &block,
		    smlm_function_id(entry), &first_block, &first, first_words,
		    first_counts, counts, units);
	if (status == STATUS_ENDED && counts_path != NULL &&
	    !write_counts(counts_path, first_counts, units))
		status = STATUS_USAGE;
	if (status == STATUS_ENDED) {
		print_end("", &first, first_words);
		if (capacity != NULL)
			print_block(&first_block);
		putchar('\n');
	}
	free(first_block.storage);
	free(block.storage);
	runner_release(&lent);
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
	uint32_t entry, capacity, stack_words;
	bool writes;
	int status;

	stack_words = RUNNER_STACK_WORDS;
	if (argc > 2 && strcmp(argv[1], "-s") == 0) {
		if (!decimal(argv[2], &stack_words) ||
		    stack_words > RUNNER_STACK_WORDS) {
			fputs(TOOL ": WORDS is no size of a stack\n", stderr);
			usage();
			return (STATUS_USAGE);
		}
		argc -= 2;
		argv += 2;
	}
	capacity = 0;
	writes = argc > 2 && strcmp(argv[1], "-w") == 0;
	if (writes) {
		if (!decimal(argv[2], &capacity) || capacity > BLOCK_BYTES_MAX) {
			fputs(TOOL ": BYTES is no size of a block\n", stderr);
			usage();
			return (STATUS_USAGE);
		}
		argc -= 2;
		argv += 2;
	}
	if (argc != 7 && argc != 8) {
		usage();
		return (STATUS_USAGE);
	}
	if (!decimal(argv[6], &entry)) {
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
			status = runner(&program, entry, stack_words,
			    writes ? &capacity : NULL, argc == 8 ? argv[7] : NULL);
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
