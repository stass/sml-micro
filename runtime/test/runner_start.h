/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The start of one process, shared by the private runners of the host test
 * build (differential_runner.c, bench_runner.c): admission of the sections
 * in the app role, the verifier's check of the admitted code, and a
 * process started on a fixed stack, scratch and object memory, made fresh
 * at every start.  Nothing is sized from the program.  Each step prints
 * its refusal as one line on standard output, the rule by its name, and a
 * runner bug or no memory ends the program with RUNNER_STATUS_USAGE and a
 * diagnostic on standard error naming the tool.
 */

#ifndef SMLM_TEST_RUNNER_START_H
#define SMLM_TEST_RUNNER_START_H

#include <stdbool.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "object.h"
#include "smlm_isa.h"

/* The exit status of a usage error, an unreadable file or no memory. */
#define	RUNNER_STATUS_USAGE	4

/*
 * The fixed process: a stack of 64 KiB, and a scratch of 4 KiB, the
 * object memory's, where region allocations go (a run that passes it
 * faults RegionLimit).
 */
#define	RUNNER_STACK_WORDS	16384u
#define	RUNNER_SCRATCH_BYTES	4096u

/*
 * The heap of the object memory: 4 MiB.  A run that fills it with live
 * objects faults HeapLimit.
 */
#ifndef RUNNER_HEAP_WORDS
#define	RUNNER_HEAP_WORDS	(UINT32_C(1) << 20)
#endif

/*
 * The admitted code and the memory its process runs in: the stack and the
 * block of its object memory, lent once by runner_admit; a process may be given
 * fewer words of the stack; each start clears
 * the stack and makes a fresh, empty object memory in the block.
 */
typedef struct runner_lent {
	smlm_code_storage_t	 code_storage;
	const smlm_code_t	*code;
	uint32_t		*stack;
	uint32_t		 stack_words;
	uint32_t		*block;
	uint32_t		 block_words;
} runner_lent_t;

/*
 * Admits sections in the app role, verifies the admitted code and lends the
 * stack and the block.  Returns false, with the refusal printed and nothing
 * left lent, when admission or the verifier refuses the code.
 */
bool	runner_admit(const char *tool, const smlm_sections_t *sections,
    runner_lent_t *lent);

/* Gives back what runner_admit lent. */
void	runner_release(runner_lent_t *lent);

/*
 * Starts a process of lent at entry in a fresh object memory made in
 * *objects_storage, since an object memory binds to one start, with its
 * state in *storage.  False, with the refusal printed, when the start
 * refuses.
 */
bool	runner_start(const char *tool, const runner_lent_t *lent,
    smlm_function_id_t entry, smlm_objects_storage_t *objects_storage,
    smlm_process_storage_t *storage, smlm_objects_t **objects,
    smlm_process_t **process);

/* The name of fault, as the instruction set names it. */
const char	*runner_fault_name(smlm_isa_fault_t fault);

#endif
