/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The bench runner: runs a compiled benchmark's image on the interpreter
 * so that a harness can time it, until smlm can start a process with an
 * object memory and report its result.  It is a stopgap of the host test
 * build, never installed or staged beside the tools, built once for each
 * dispatch strategy against the runtime's ordinary definitions: no test
 * counters, no watchdog.  Built with SMLM_EVERY_DISPATCH, over the runtime
 * that counts, it is the bench counter instead, whose line for a program
 * that ended closes with "steps N", the instructions the run started, the
 * same under every strategy and heap size.  Given --starts,
 * the counter then lists the code, one line for each instruction in the
 * order of the PC, as the runtime's one reader of operands reads it:
 *
 *	PC MNEMONIC A B IMM FIELD STARTS
 *
 * All but the mnemonic are in decimal, and an operand the opcode does not
 * have is 0.  PC, in bytes, is where the instruction starts.  IMM is the
 * trailing unit and FIELD the byte after it; a branch's IMM is signed, its
 * delta from its own PC.  STARTS is how often the instruction started, 0 where it never did: once for one that faults, and once for one
 * that a pause or a collection interrupts.  The starts add up to N.
 *
 * Built with SMLM_TRACE_STEPS too, the counter is the bench tracer: each line
 * of its listing goes on with what step_trace.h prints of the instruction.
 *
 *	bench_runner IMAGE
 *	bench_counter [--starts] IMAGE
 *	bench_tracer [--starts] IMAGE
 *
 * IMAGE is an image as smlmc build writes it, read by the tools' one reader of
 * files under the image cap and by the runtime's container reader.  Its
 * sections are admitted in the app role and verified, and one process starts
 * at function 0, the program's main, on the fixed stack, scratch and object
 * memory of runner_start.h.  It runs with collection on, given the engine's
 * turn quantum per call, a YIELD resumed by the next call, until it ends.  The
 * fuel is counted in 64 bits with no cap: the deadline is the harness's, and
 * the runner reads no clock.
 *
 * It prints one line on standard output, and the exit status says which:
 *
 *	0  ended     "returned W... fuel F heap_bytes H collections C
 *	             objects_allocated uncounted": each returned word in eight
 *	             hexadecimal digits, first word first; or "faulted NAME"
 *	             or "halted W" in place of "returned W..."; F the fuel
 *	             spent, H the fixed size of the heap, C the collections
 *	             that finished.  The runtime does not count the objects a
 *	             process allocates, and the line says so.
 *	2  refused   "refused at container: rule N", N the container reader's
 *	             rule (smlm-verify names it); or the admission,
 *	             verification or start refusal of runner_start.h
 *	4  usage     a usage error, a file that cannot be read or no memory;
 *	             a diagnostic on standard error
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "admission.h"
#include "container.h"
#include "instr.h"
#include "interp.h"
#include "object.h"
#include "runner_start.h"
#include "section_file.h"
#include "smlm_isa.h"
#include "units.h"
#include "unstopped.h"

#ifdef SMLM_TRACE_STEPS
#include "step_trace.h"
#endif

#ifdef SMLM_EVERY_DISPATCH
#ifdef SMLM_TRACE_STEPS
#define	TOOL	"bench_tracer"
#else
#define	TOOL	"bench_counter"
#endif
#define	USAGE	TOOL " [--starts] IMAGE"
#else
#define	TOOL	"bench_runner"
#define	USAGE	TOOL " IMAGE"
#endif

/* The exit statuses. */
enum {
	STATUS_ENDED = 0,
	STATUS_REFUSED = 2,
	STATUS_USAGE = RUNNER_STATUS_USAGE,
};

/* The entry function: smlmc build places main first. */
#define	ENTRY	UINT32_C(0)

static void	take_starts(int *argc, char ***argv);
static int	run(const runner_lent_t *lent, size_t code_bytes);
static int	runner(const uint8_t *bytes, size_t size);

int
main(int argc, char *argv[])
{
	section_file_t image = { .bytes = NULL };
	size_t cap;
	int status;

	take_starts(&argc, &argv);
	if (argc != 2) {
		fputs("usage: " USAGE "\n", stderr);
		return (STATUS_USAGE);
	}
	if (!image_cap(TOOL, &cap) ||
	    !section_read(TOOL, (untrusted_text_t){ argv[1] }, cap, &image))
		return (STATUS_USAGE);
	status = runner(image.bytes, image.size);
	free(image.bytes);

	/* A line that did not reach its stream is no result. */
	if (fflush(stdout) != 0 || ferror(stdout)) {
		fputs(TOOL ": cannot write the result\n", stderr);
		return (STATUS_USAGE);
	}
	return (status);
}

/*
 * Reads the image's container, admits and verifies its sections and runs
 * the process.  Returns the exit status, its line printed.
 */
static int
runner(const uint8_t *bytes, size_t size)
{
	smlm_container_rule_t rule;
	smlm_container_t container;
	smlm_sections_t sections;
	runner_lent_t lent;
	uint8_t app[SMLM_IMAGE_APP_QUOTA_SIZE];
	int status;

	rule = smlm_container_read(bytes, size, &container);
	if (rule != SMLM_CONTAINER_ACCEPTED) {
		printf("refused at container: rule %d\n", (int)rule);
		return (STATUS_REFUSED);
	}
	sections = smlm_image_sections(&container);
	/*
	 * The one process is ENTRY's, on the runner's memory: the figures of
	 * the app stay, with no class and no restart of one.
	 */
	if (sections.quotas_bytes > SMLM_IMAGE_APP_QUOTA_SIZE) {
		memcpy(app, sections.quotas, sizeof(app));
		memset(app + SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_OFFSET, 0,
		    SMLM_IMAGE_APP_QUOTA_RESTART_COUNT_SIZE);
		sections.quotas = app;
		sections.quotas_bytes = sizeof(app);
	}
	sections.class_count = 0;
	sections.start_words =
	    smlm_admission_start_words(sections.constants_bytes);
	/* calloc(0, ...) may return NULL; one more costs nothing. */
	sections.starts = calloc(sections.start_words + 1,
	    sizeof(*sections.starts));
	if (sections.starts == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		return (STATUS_USAGE);
	}
	if (!runner_admit(TOOL, &sections, &lent))
		status = STATUS_REFUSED;
	else {
		status = run(&lent, sections.code_bytes);
		runner_release(&lent);
	}
	free(sections.starts);
	return (status);
}

#ifdef SMLM_EVERY_DISPATCH

/* How many times the instruction at each code unit was started. */
static smlm_pc_counts_t starts_by_unit;

/* Whether the code is listed with them. */
static bool starts_listed;

/* Takes --starts, where the counter was given it, from the arguments. */
static void
take_starts(int *argc, char ***argv)
{
	if (*argc < 2 || strcmp((*argv)[1], "--starts") != 0)
		return;
	starts_listed = true;
	(*argc)--;
	(*argv)++;
}

static void
steps_init(size_t code_bytes)
{
	starts_by_unit.units = (uint32_t)code_bytes;
	starts_by_unit.counts = calloc(starts_by_unit.units + 1,
	    sizeof(*starts_by_unit.counts));
	if (starts_by_unit.counts == NULL) {
		fputs(TOOL ": out of memory\n", stderr);
		exit(STATUS_USAGE);
	}
}

static smlm_call_t
call(smlm_process_t *process, uint32_t quantum)
{
	smlm_call_work_t work;

#ifdef SMLM_RUNNER_SEED_LAST_CALL
	/* The seeded fault: only the last call's starts are kept. */
	memset(starts_by_unit.counts, 0,
	    starts_by_unit.units * sizeof(*starts_by_unit.counts));
#endif
	return (smlm_interpret_by(SMLM_DISPATCH_SWITCH, process,
	    smlm_fuel(quantum), &smlm_unstopped, &work, &starts_by_unit));
}

static void
steps_print(void)
{
	uint64_t steps = 0;

	for (uint32_t unit = 0; unit < starts_by_unit.units; unit++)
		steps += starts_by_unit.counts[unit];
	printf(" steps %llu", (unsigned long long)steps);
}

/* The bytes from the start of instr to the start of the next instruction. */
static uint32_t
units_of(const smlm_test_instr_t *instr)
{
#ifdef SMLM_RUNNER_SEED_OPERAND
	/* The seeded fault: operand B is taken for the next instruction. */
	return (instr->units - (instr->opcode.b != SMLM_ISA_OPERAND_NONE));
#else
	return (instr->units);
#endif
}

/*
 * Lists code with its starts.  The functions of admitted code tile it, so
 * each instruction starts where the one before it ends.
 */
static void
starts_list(const smlm_code_t *code)
{
	smlm_test_instr_t instr;
	uint32_t pc;

	for (pc = 0; pc < starts_by_unit.units; pc += units_of(&instr)) {
		if (!smlm_test_instr_at(code, pc, &instr)) {
			fprintf(stderr, TOOL ": no instruction at %lu\n",
			    (unsigned long)pc);
			exit(STATUS_USAGE);
		}
		printf("%lu %s %lu %lu %ld %lu %llu", (unsigned long)pc,
		    instr.opcode.mnemonic, (unsigned long)instr.a,
		    (unsigned long)instr.b, (long)instr.imm,
		    (unsigned long)instr.field,
		    (unsigned long long)starts_by_unit.counts[pc]);
#ifdef SMLM_TRACE_STEPS
		step_trace_print(pc);
#endif
		putchar('\n');
	}
}

/* The tracer traces the run on the memory lent; the counter does nothing. */
static void
trace_start(const runner_lent_t *lent)
{
#ifdef SMLM_TRACE_STEPS
	step_trace_start(lent->code, starts_by_unit.units, lent->stack,
	    RUNNER_STACK_WORDS, lent->block_words);
	starts_by_unit.started = step_trace_step;
#else
	(void)lent;
#endif
}

/* Ends the trace, which cannot follow the objects that a collection moves. */
static void
trace_end(const smlm_objects_t *objects)
{
#ifdef SMLM_TRACE_STEPS
	if (smlm_objects_collections(objects).count > 0) {
		fputs(TOOL ": the run collected\n", stderr);
		exit(STATUS_USAGE);
	}
	step_trace_end();
#else
	(void)objects;
#endif
}

/* Lists the code when asked to and gives the counts back. */
static void
starts_end(const smlm_code_t *code)
{
	if (starts_listed)
		starts_list(code);
	free(starts_by_unit.counts);
}

#else

static void
take_starts(int *argc, char ***argv)
{
	(void)argc;
	(void)argv;
}

static void
steps_init(size_t code_bytes)
{
	(void)code_bytes;
}

static smlm_call_t
call(smlm_process_t *process, uint32_t quantum)
{
	return (smlm_interpret(process, smlm_fuel(quantum), &smlm_unstopped));
}

static void
steps_print(void)
{
}

static void
starts_end(const smlm_code_t *code)
{
	(void)code;
}

static void
trace_start(const runner_lent_t *lent)
{
	(void)lent;
}

static void
trace_end(const smlm_objects_t *objects)
{
	(void)objects;
}

#endif

/*
 * Starts the process of lent, of code_bytes of code, at ENTRY and runs it to
 * its end, one turn's quantum per call.  Returns the exit status, its line
 * and the counter's listing printed.
 */
static int
run(const runner_lent_t *lent, size_t code_bytes)
{
	smlm_objects_storage_t objects_storage;
	smlm_process_storage_t storage;
	smlm_objects_t *objects;
	smlm_process_t *process;
	smlm_call_t got;
	uint64_t spent;
	uint32_t quantum, i;

	if (!runner_start(TOOL, lent, smlm_function_id(ENTRY),
	    &objects_storage, &storage, &objects, &process))
		return (STATUS_REFUSED);
	steps_init(code_bytes);
	trace_start(lent);
	spent = 0;
	quantum = SMLM_ISA_TURN_SIZE;
	for (;;) {
		got = call(process, quantum);
		spent += quantum - got.left.raw;
		quantum = SMLM_ISA_TURN_SIZE;
		switch (got.result) {
		case SMLM_ISA_RESULT_OUT_OF_FUEL:
			/* The next call gives what the pending step needs. */
			if (got.needed.raw > quantum)
				quantum = got.needed.raw;
			continue;
		case SMLM_ISA_RESULT_YIELDED:
			continue;
		case SMLM_ISA_RESULT_RETURNED:
			fputs("returned", stdout);
			for (i = 0; i < got.words && i < RUNNER_STACK_WORDS;
			    i++)
				printf(" %08lx",
				    (unsigned long)lent->stack[i]);
			break;
		case SMLM_ISA_RESULT_FAULTED:
			printf("faulted %s", runner_fault_name(got.fault));
			break;
		case SMLM_ISA_RESULT_HALTED:
			printf("halted %08lx", (unsigned long)got.value);
			break;
		case SMLM_ISA_RESULT_WAITING:	/* the process is alone */
		case SMLM_ISA_RESULT_STOPPED:	/* no flag stops these calls */
		default:
			fprintf(stderr, TOOL ": the interpreter gave result "
			    "%d\n", (int)got.result);
			return (STATUS_USAGE);
		}
		break;
	}
	printf(" fuel %llu heap_bytes %lu collections %llu "
	    "objects_allocated uncounted", (unsigned long long)spent,
	    (unsigned long)(RUNNER_HEAP_WORDS * sizeof(uint32_t)),
	    (unsigned long long)smlm_objects_collections(objects).count);
	steps_print();
	putchar('\n');
	trace_end(objects);
	starts_end(lent->code);
	return (STATUS_ENDED);
}
