/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The memory of processes: the block of one, where its records, its stack
 * and its object memory lie in one contiguous run of bytes, from the sizes
 * its class states; and the layout of an app's processes, whose blocks lie
 * one after another, class by class, in the memory each class names, behind
 * the app's table of process slots.
 */

#ifndef SMLM_PROCESS_BLOCK_H
#define SMLM_PROCESS_BLOCK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "object.h"
#include "smlmicro.h"
#include "units.h"

/*
 * The entries of every process's mark stack.  A deeper structure than they
 * hold is marked by further passes over the heap, so the count changes a
 * collection's cost and never its result.
 */
#define	SMLM_MARK_STACK_ENTRIES	UINT32_C(32)

/*
 * The parts of a block of bytes bytes, by their offsets from its start,
 * which is aligned to SMLM_ARENA_ALIGN: the process's storage at 0, the
 * storage of its object memory, its stack, and the block of its object
 * memory, laid out as memory says.
 */
typedef struct smlm_process_block smlm_process_block_t;

struct smlm_process_block {
	size_t			bytes;
	size_t			objects_at;
	size_t			stack_at;
	size_t			memory_at;
	smlm_words_t		stack_words;
	uint32_t		memory_words;
	uint32_t		scratch_bytes;
	smlm_block_layout_t	memory;
};

/*
 * Lays out the block of a process of class c, whose sizes may be any: a
 * part of a word at the end of one is left out.  Returns false, with *out
 * unchanged, when the block would hold 2^31 bytes or more, past which an
 * offset in it is no reference.
 */
bool		smlm_process_block(const smlm_class_t *c,
    smlm_process_block_t *out);

/*
 * Starts the process of class c in the bytes at base, which are a block as
 * laid out: its object memory over code's shapes and constants, its entry
 * at the class's entry function.  Returns the start's outcome, refused by
 * the class rule that c breaks against code.
 */
smlm_start_outcome_t smlm_process_block_start(const smlm_process_block_t *block,
    void *base, const smlm_class_t *c, const smlm_code_t *code,
    smlm_process_t **process);

/* The stack of a process started in the block at base. */
const uint32_t	*smlm_process_block_stack(const smlm_process_block_t *block,
    const void *base);

/*
 * What the engine keeps of a process outside its block: the process while it
 * has steps to run, NULL once it has ended, by the call end; and its stack,
 * whose words stay as the end left them.
 */
typedef struct smlm_process_slot smlm_process_slot_t;

struct smlm_process_slot {
	smlm_process_t	*process;
	const uint32_t	*stack;
	smlm_call_t	 end;
};

/*
 * Where the processes of an app lie in the blocks its load takes: the table of
 * their slots and the words that hold a ready bit for each, in the NORMAL
 * block; then the blocks of each class, in the block of its memory class.
 * normal and fast are the bytes laid out so far.
 */
typedef struct smlm_app_layout smlm_app_layout_t;

struct smlm_app_layout {
	size_t	slots_at;
	size_t	ready_at;
	size_t	normal;
	size_t	fast;
};

/*
 * Begins the layout of an app of slots process slots, whose tables follow the
 * first at bytes of its NORMAL block.  Returns false, with *l unchanged, when
 * the size passes the target's.
 */
bool		smlm_app_layout(size_t at, uint32_t slots,
    smlm_app_layout_t *l);

/*
 * The blocks of a class: the first at offset at of the load's block of its
 * memory class, and each stride bytes after the one before it, both multiples
 * of SMLM_ARENA_ALIGN.
 */
typedef struct smlm_block_run smlm_block_run_t;

struct smlm_block_run {
	size_t	at;
	size_t	stride;
};

/*
 * Lays out the run of the app's next class, slots blocks of bytes bytes each,
 * in memory class memory, FAST or NORMAL, past the end of every run before it.
 * The work is the same for any count of slots.  Returns false, with *l and
 * *run unchanged, when the size passes the target's.
 */
bool		smlm_app_layout_class(smlm_app_layout_t *l,
    smlm_memory_class memory, size_t bytes, uint32_t slots,
    smlm_block_run_t *run);

#endif
