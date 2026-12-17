/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The differential test runner: the VM side of the compiler's differential
 * test (plan M4.8a, design section 18 "Differential testing") until smlm
 * exists.  It is a stopgap of the host test build (tracker
 * differential_runner_stopgap), never installed or staged beside the
 * tools, and it never grows: a test that needs more than it does waits for
 * smlm (M4.8b).
 *
 *	differential_runner FUNCTIONS CODE ENTRY
 *
 * FUNCTIONS and CODE are files holding a function table and a code
 * section, as smlmc build writes them, read by the tools' one reader of
 * section files (section_file.h); ENTRY is the decimal ID of the function
 * to start.  The code is admitted in the app role, and one process starts
 * at ENTRY with STACK_WORDS words of stack, SCRATCH_BYTES of scratch and
 * no test object.  It runs in every mode of support.h (each dispatch
 * strategy, block fuel charging off and on) under every schedule of
 * quanta below, each from a fresh start; a YIELD is resumed by the next
 * call.  Every run must end the same way, with the same returned words or
 * fault, after the same fuel: the VM is checked against itself.  What the
 * words mean is the harness's question; this program knows no type and no
 * value.
 *
 * It prints one line on standard output, and the exit status says which:
 *
 *	0  ended          "returned W... fuel F": each returned word in
 *	                  eight hexadecimal digits, first word first; or
 *	                  "faulted NAME fuel F", NAME the fault's name in
 *	                  spec/isa; F the fuel the run spent, in decimal
 *	1  disagree       "disagree: ..." naming the mode and schedule whose
 *	                  run differs from the first run
 *	2  refused        "refused at admission: RULE..." or "refused at
 *	                  start: RULE", the rule's name in spec/image or
 *	                  spec/isa: code smlmc wrote that the runtime refuses
 *	                  is a compiler bug
 *	3  no verdict     "no verdict: fuel cap": the first run spent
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
#include "smlm_image.h"
#include "smlm_isa.h"
#include "support.h"
#include "units.h"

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
 * at most 3; and scratch that no instruction allocates from yet.
 */
#define	STACK_WORDS	16384u
#define	SCRATCH_BYTES	4096u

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

/* The admitted code and its process, in one mode. */
typedef struct lent {
	smlm_code_storage_t	 code_storage;
	const smlm_code_t	*code;
	smlm_advance_t		*advances;
	uint32_t		*stack;
	smlm_mode_t		 mode;
} lent_t;

static bool		 admit(const section_file_t *table,
			    const section_file_t *code, smlm_mode_t mode,
			    lent_t *lent);
static const char	*class_rule_name(smlm_isa_class_rule_t rule);
static const char	*fault_name(smlm_isa_fault_t fault);
static const char	*form_rule_name(smlm_image_form_rule_t rule);
static uint32_t		 next_derived(derived_t *derived);
static const char	*reason_name(smlm_isa_reason_t reason);
static uint32_t		 input_hash(const section_file_t *table,
			    const section_file_t *code, uint32_t entry);
static void		 print_end(const char *prefix, const end_t *end,
			    const uint32_t *words);
static int		 run(const lent_t *lent, smlm_function_id_t entry,
			    size_t schedule, uint32_t hash, end_t *end);
static bool		 same_end(const end_t *a, const uint32_t *words_a,
			    const end_t *b, const uint32_t *words_b);
static int		 runner(const section_file_t *table,
			    const section_file_t *code, uint32_t entry);
static void		 usage(void);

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
form_rule_name(smlm_image_form_rule_t rule)
{
	switch (rule) {
	SMLM_IMAGE_FORM_RULE_LIST(NAME_CASE)
	}
	return ("unknown_form_rule");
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
	fputs("usage: " TOOL " FUNCTIONS CODE ENTRY\n", stderr);
}

/* FNV-1a over the two sections and the entry: the derived schedule's seed. */
static uint32_t
input_hash(const section_file_t *table, const section_file_t *code,
    uint32_t entry)
{
	uint32_t h = UINT32_C(2166136261);
	size_t i;

	for (i = 0; i < table->size; i++)
		h = (h ^ table->bytes[i]) * UINT32_C(16777619);
	for (i = 0; i < code->size; i++)
		h = (h ^ code->bytes[i]) * UINT32_C(16777619);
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
 * block charging, and lends a stack; returns false, with the refusal
 * printed, when admission refuses the code.  Exits on no memory.
 */
static bool
admit(const section_file_t *table, const section_file_t *code,
    smlm_mode_t mode, lent_t *lent)
{
	smlm_sections_t sections = {
		.table = table->bytes,
		.code = code->bytes,
		.table_bytes = table->size,
		.code_bytes = code->size,
	};
	smlm_refusal_t refusal;
	smlm_admission_outcome_t outcome;
	size_t scratch_bytes, count;
	void *scratch;

	lent->mode = mode;
	scratch_bytes = smlm_admission_scratch_bytes(code->size);
	count = smlm_admission_advance_count(code->size);
	/* malloc(0) may return NULL; one more costs nothing. */
	scratch = malloc(scratch_bytes + 1);
	lent->advances = mode.block_charging ?
	    calloc(count + 1, sizeof(*lent->advances)) : NULL;
	lent->stack = calloc(STACK_WORDS, sizeof(*lent->stack));
	if (scratch == NULL || lent->stack == NULL ||
	    (mode.block_charging && lent->advances == NULL)) {
		fputs(TOOL ": out of memory\n", stderr);
		exit(STATUS_USAGE);
	}
	outcome = smlm_admit(SMLM_ISA_ROLE_APP, &sections, scratch,
	    scratch_bytes, lent->advances, lent->advances == NULL ? 0 : count,
	    &lent->code_storage, &lent->code, &refusal);
	free(scratch);
	if (outcome == SMLM_ADMITTED)
		return (true);
	if (outcome != SMLM_REFUSED) {
		/* The memory lent is what admission asked for: a runner bug. */
		fprintf(stderr, TOOL ": admission gave no verdict (outcome "
		    "%d)\n", (int)outcome);
		exit(STATUS_USAGE);
	}
	if (refusal.kind == SMLM_REFUSAL_FORM)
		printf("refused at admission: %s\n",
		    form_rule_name(refusal.form.rule));
	else
		printf("refused at admission: %s, function %lu, pc %lu\n",
		    reason_name(refusal.instruction.rule),
		    (unsigned long)refusal.instruction.function.raw,
		    (unsigned long)refusal.instruction.pc.raw);
	return (false);
}

/*
 * Starts the process of lent at entry and runs it under the schedule until
 * it ends or spends FUEL_CAP, writing the end to *end.  Returns
 * STATUS_ENDED, or STATUS_REFUSED, with the refusal printed, when the
 * start refuses the request.
 */
static int
run(const lent_t *lent, smlm_function_id_t entry, size_t schedule,
    uint32_t hash, end_t *end)
{
	smlm_start_t request = {
		.code = lent->code,
		.object = NULL,
		.stack = lent->stack,
		.entry = entry,
		.stack_words = smlm_words(STACK_WORDS),
		.scratch_bytes = SCRATCH_BYTES,
	};
	smlm_process_storage_t storage;
	smlm_process_t *process;
	smlm_start_outcome_t started;
	smlm_watch_t watch = { .what = TOOL, .mode = lent->mode };
	smlm_fuel_work_t work;
	derived_t derived = { .state = hash == 0 ? 1 : hash };
	smlm_call_t got;
	uint64_t spent;
	uint32_t quantum, needed;

	started = smlm_process_start(&request, &storage, &process);
	if (!started.started) {
		printf("refused at start: %s\n",
		    class_rule_name(started.refused));
		return (STATUS_REFUSED);
	}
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
		    smlm_fuel(quantum), &work);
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
 * Runs every mode under every schedule and compares each end with the
 * first; returns the exit status, its line printed.
 */
static int
runner(const section_file_t *table, const section_file_t *code,
    uint32_t entry)
{
	lent_t lent;
	end_t first = { .ending = ENDING_CAPPED }, end;
	uint32_t *first_words, hash;
	size_t m, s;
	bool capped;
	int status;

	hash = input_hash(table, code, entry);
	first_words = calloc(STACK_WORDS, sizeof(*first_words));
	if (first_words == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		return (STATUS_USAGE);
	}
	capped = false;
	status = STATUS_ENDED;
	for (m = 0; m < SMLM_MODES && status == STATUS_ENDED; m++) {
		if (!admit(table, code, smlm_mode_number(m), &lent))
			status = STATUS_REFUSED;
		for (s = 0; s < SCHEDULES && status == STATUS_ENDED; s++) {
			status = run(&lent, smlm_function_id(entry), s, hash,
			    &end);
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
			}
		}
		free(lent.advances);
		free(lent.stack);
	}
	if (status == STATUS_ENDED && capped) {
		puts("no verdict: fuel cap");
		status = STATUS_NO_VERDICT;
	} else if (status == STATUS_ENDED) {
		print_end("", &first, first_words);
		putchar('\n');
	}
	free(first_words);
	return (status);
}

int
main(int argc, char *argv[])
{
	section_file_t table = { .bytes = NULL }, code = { .bytes = NULL };
	size_t table_cap, code_cap;
	unsigned long entry;
	char *rest;
	int status;

	if (argc != 4) {
		usage();
		return (STATUS_USAGE);
	}
	errno = 0;
	entry = strtoul(argv[3], &rest, 10);
	if (argv[3][0] < '0' || argv[3][0] > '9' || *rest != '\0' ||
	    errno != 0 || entry > UINT32_MAX) {
		fputs(TOOL ": ENTRY is no function ID: ", stderr);
		put_untrusted(stderr, (untrusted_text_t){ argv[3] });
		fputc('\n', stderr);
		usage();
		return (STATUS_USAGE);
	}
	if (!section_caps(TOOL, &table_cap, &code_cap))
		return (STATUS_USAGE);

	status = STATUS_USAGE;
	if (section_read(TOOL, (untrusted_text_t){ argv[1] }, table_cap,
	    &table) &&
	    section_read(TOOL, (untrusted_text_t){ argv[2] }, code_cap, &code))
		status = runner(&table, &code, (uint32_t)entry);
	free(table.bytes);
	free(code.bytes);

	/* A line that did not reach its stream is no verdict. */
	if (fflush(stdout) != 0 || ferror(stdout)) {
		fputs(TOOL ": cannot write the result\n", stderr);
		return (STATUS_USAGE);
	}
	return (status);
}
