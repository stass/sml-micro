/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interpreter's process: its start and its saved state.  The process
 * type is complete here alone.
 *
 * The start judges the request before it writes anything: the entry must
 * be a function of the code, and that function's frame must fit the
 * stack.  Admission has kept every operand of every instruction of that
 * function inside its frame, so a process that starts can name no word
 * outside its stack.  The start then clears the stack and writes the
 * saved state, with the admitted code copied in, so the process holds no
 * reference to a descriptor its caller could reuse.  The request is read
 * once, so what is checked is what is used.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "smlm_isa.h"
#include "units.h"

/*
 * A process.  What it started with: its code, a copy of the caller's
 * admitted code in code_storage; its stack; its test byte object (owner 0
 * when it has none).  Its saved state: the PC, the status, and the region
 * state, which is the current bump offset and ceiling and the marks in use,
 * marks[0] the outermost and marks[depth - 1] the innermost.  The words of
 * the frame are the stack's.
 */
struct smlm_process {
	smlm_code_storage_t	 code_storage;
	const smlm_code_t	*code;		/* the copy in code_storage */
	uint32_t		*stack;
	smlm_test_object_t	 object;
	smlm_region_state_t	 marks[SMLM_ISA_REGION_MARKS];
	smlm_region_state_t	 region;
	smlm_words_t		 stack_words;
	uint32_t		 depth;
	smlm_code_units_t	 pc;
	smlm_isa_status_t	 status;
};

_Static_assert(sizeof(smlm_process_t) <= sizeof(smlm_process_storage_t),
    "smlm_process_storage_t is too small for a process");
_Static_assert(_Alignof(smlm_process_t) <= _Alignof(smlm_process_storage_t),
    "smlm_process_storage_t is too weakly aligned for a process");

static smlm_process_t *cleared(smlm_process_storage_t *storage);

smlm_start_outcome_t
smlm_process_start(const smlm_start_t *start, smlm_process_storage_t *storage,
    smlm_process_t **process)
{
	smlm_function_t entry;
	smlm_process_t *p;
	smlm_start_t request;
	uint32_t i;

	request = *start;
	if (!smlm_code_function(request.code, request.entry, &entry))
		return (SMLM_ENTRY_FUNCTION_MISSING);
	/* The frame is slots 0 to last_slot, and last_slot is below 256. */
	if (entry.last_slot.raw >= request.stack_words.raw)
		return (SMLM_ENTRY_FRAME_EXCEEDS_STACK);

	/* The stack holds no argument word, so all of it is zero. */
	for (i = 0; i < request.stack_words.raw; i++)
		request.stack[i] = 0;

	p = cleared(storage);
	p->code = smlm_code_copy(request.code, &p->code_storage);
	p->stack = request.stack;
	p->stack_words = request.stack_words;
	if (request.object != NULL)
		p->object = *request.object;
	p->region.ceiling = request.scratch_bytes;
	p->pc = entry.entry;
	p->status = SMLM_ISA_STATUS_READY;
	*process = p;
	return (SMLM_STARTED);
}

smlm_isa_status_t
smlm_process_status(const smlm_process_t *process)
{
	return (process->status);
}

smlm_code_units_t
smlm_process_pc(const smlm_process_t *process)
{
	return (process->pc);
}

smlm_region_state_t
smlm_process_region(const smlm_process_t *process)
{
	return (process->region);
}

uint32_t
smlm_process_depth(const smlm_process_t *process)
{
	return (process->depth);
}

bool
smlm_process_mark(const smlm_process_t *process, uint32_t level,
    smlm_region_state_t *saved)
{
	if (level == 0 || level > process->depth)
		return (false);
	*saved = process->marks[level - 1];
	return (true);
}

/*
 * The process storage with every byte zero, as the process in it: a field
 * that the start does not set, such as the depth, the marks and the bump
 * offset, is zero.  This is the one place the caller's storage becomes a
 * process; the runtime's build without strict aliasing lets it, whatever
 * type the caller declared the storage with.
 */
static smlm_process_t *
cleared(smlm_process_storage_t *storage)
{
	size_t i;

	for (i = 0; i < sizeof(storage->interpreter_only); i++)
		storage->interpreter_only[i] = 0;
	return ((smlm_process_t *)(void *)storage);
}
