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
 * same under every strategy, way of charging and heap size.
 *
 *	bench_runner IMAGE
 *
 * IMAGE is an image as smlmc build writes it, read by the tools' one
 * reader of files under the image cap and by the runtime's container
 * reader.  Its sections are admitted in the app role with the advances of
 * block fuel charging and verified, and one process starts at function 0,
 * the program's main, on the fixed stack, scratch and object memory of
 * runner_start.h.  It runs with block charging on and collection on,
 * given the engine's turn quantum per call, a YIELD resumed by the next
 * call, until it ends.  The fuel is counted in 64 bits with no cap: the
 * deadline is the harness's, and the runner reads no clock.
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

#include "admission.h"
#include "container.h"
#include "interp.h"
#include "object.h"
#include "runner_start.h"
#include "section_file.h"
#include "smlm_isa.h"
#include "units.h"

#define	TOOL	"bench_runner"

/* The exit statuses. */
enum {
	STATUS_ENDED = 0,
	STATUS_REFUSED = 2,
	STATUS_USAGE = RUNNER_STATUS_USAGE,
};

/* The entry function: smlmc build places main first. */
#define	ENTRY	UINT32_C(0)

static int	run(const runner_lent_t *lent, size_t code_bytes);
static int	runner(const uint8_t *bytes, size_t size);

int
main(int argc, char *argv[])
{
	section_file_t image = { .bytes = NULL };
	size_t cap;
	int status;

	if (argc != 2) {
		fputs("usage: " TOOL " IMAGE\n", stderr);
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
	int status;

	rule = smlm_container_read(bytes, size, &container);
	if (rule != SMLM_CONTAINER_ACCEPTED) {
		printf("refused at container: rule %d\n", (int)rule);
		return (STATUS_REFUSED);
	}
	sections = smlm_image_sections(&container);
	/* The one process is ENTRY's, on the runner's memory. */
	sections.classes_bytes = 0;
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
	if (!runner_admit(TOOL, &sections, true, &lent))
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

static void
steps_init(size_t code_bytes)
{
	starts_by_unit.units = (uint32_t)(code_bytes / SMLM_ISA_CODE_UNIT_BYTES);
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

	return (smlm_interpret_by(SMLM_DISPATCH_SWITCH, process,
	    smlm_fuel(quantum), &work, &starts_by_unit));
}

static void
steps_print(void)
{
	uint64_t steps = 0;

	for (uint32_t unit = 0; unit < starts_by_unit.units; unit++)
		steps += starts_by_unit.counts[unit];
	free(starts_by_unit.counts);
	printf(" steps %llu", (unsigned long long)steps);
}

#else

static void
steps_init(size_t code_bytes)
{
	(void)code_bytes;
}

static smlm_call_t
call(smlm_process_t *process, uint32_t quantum)
{
	return (smlm_interpret(process, smlm_fuel(quantum)));
}

static void
steps_print(void)
{
}

#endif

/*
 * Starts the process of lent, of code_bytes of code, at ENTRY and runs it to
 * its end, one turn's quantum per call.  Returns the exit status, its line
 * printed.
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
	spent = 0;
	quantum = SMLM_ISA_TURN_SIZE;
	for (;;) {
		got = call(process, quantum);
		spent += quantum - got.left.raw;
		quantum = SMLM_ISA_TURN_SIZE;
		switch (got.result) {
		case SMLM_ISA_RESULT_OUT_OF_FUEL:
			/*
			 * A paid run's advance is asked for whole: the next
			 * call gives at least the fuel the pending step needs.
			 */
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
	return (STATUS_ENDED);
}
