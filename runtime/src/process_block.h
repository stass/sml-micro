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
#include "peers.h"
#include "smlmicro.h"
#include "smlm_image.h"
#include "units.h"

/*
 * The entries of every process's mark stack.  A deeper structure than they
 * hold is marked by further passes over the heap, so the count changes a
 * collection's cost and never its result.
 */
#define	SMLM_MARK_STACK_ENTRIES	UINT32_C(32)
static_assert(SMLM_MARK_STACK_ENTRIES * 2 * SMLM_IMAGE_WORD_BYTES >=
    SMLM_IMAGE_GREATEST_MESSAGE_LIMIT,
    "a send packs the longest message in the mark stack");

/*
 * The parts of a block of bytes bytes, by their offsets from its start,
 * which is aligned to SMLM_ARENA_ALIGN: the process's storage at 0, the
 * storage of its object memory, the record of its mailbox, its stack, the
 * block of its object memory, laid out as memory says, the ring of its
 * mailbox, and its registration slots, each with room for a message of
 * message_limit bytes.  A class without a mailbox has neither its record nor
 * its ring, and one without registrations ends with the ring.
 */
typedef struct smlm_process_block smlm_process_block_t;

struct smlm_process_block {
	size_t			bytes;
	size_t			objects_at;
	size_t			inbox_at;
	size_t			stack_at;
	size_t			memory_at;
	size_t			ring_at;
	size_t			registrations_at;
	smlm_words_t		stack_words;
	uint32_t		memory_words;
	uint32_t		scratch_bytes;
	uint32_t		ring_words;	/* 0 without a mailbox */
	uint32_t		message_limit;
	smlm_block_layout_t	memory;
};

/*
 * Lays out the block of a process of class c, whose sizes may be any, in an app
 * of the message limit, at most SMLM_IMAGE_GREATEST_MESSAGE_LIMIT: a part of a
 * word at the end of one is left out.  Returns false, with *out
 * unchanged, when the block would hold 2^31 bytes or more, past which an
 * offset in it is no reference.
 */
bool		smlm_process_block(const smlm_class_t *c,
    uint32_t message_limit, smlm_process_block_t *out);

/*
 * Starts the process of class c in slot slot of peers, which holds none, in the
 * bytes at base, which are a block as laid out: its object memory over code's
 * shapes and constants, its mailbox empty, its entry at the class's entry
 * function, and the words of the devices that the slot holds in the first slots
 * of its frame, so each process of a slot starts with the same.  Returns the
 * start's outcome, refused by the class rule that c breaks against code, which
 * leaves the slot as it was.
 */
smlm_start_outcome_t smlm_process_block_start(const smlm_process_block_t *block,
    void *base, const smlm_class_t *c, const smlm_code_t *code,
    const smlm_peers_t *peers, uint32_t slot);

/*
 * Starts the next process in slot slot, which must be empty
 * (smlm_process_slot_can_begin): one that smlm_process_block_start() started there
 * with the same arguments has ended and is cleaned up.  Of the block it writes
 * the process's storage and its stack alone, and relies on the cleanup for the
 * object memory, the ring and the registration slots.
 */
smlm_start_outcome_t smlm_process_block_begin(const smlm_process_block_t *block,
    void *base, const smlm_class_t *c, const smlm_code_t *code,
    const smlm_peers_t *peers, uint32_t slot);

/*
 * Where the processes of an app lie in the blocks its load takes: the record
 * of its processes, the table of their slots, the words that hold a ready bit
 * for each, those that hold the slot of each service, and the due times of the
 * processes' timer entries, in the NORMAL block; then the blocks of each
 * class, in the block of its memory class. normal and fast are the bytes laid
 * out so far.
 */
typedef struct smlm_app_layout smlm_app_layout_t;

struct smlm_app_layout {
	size_t	peers_at;
	size_t	slots_at;
	size_t	ready_at;
	size_t	services_at;
	size_t	timers_at;
	size_t	normal;
	size_t	fast;
};

/*
 * Begins the layout of an app of slots process slots, services services and
 * timers timer entries, whose tables follow the first at bytes of its NORMAL
 * block.  Returns false, with *l unchanged, when
 * the size passes the target's.
 */
bool		smlm_app_layout(size_t at, uint32_t slots, uint32_t services,
    uint32_t timers, smlm_app_layout_t *l);

/*
 * The peers of an app so laid out, in the bytes at normal, which are zero:
 * its slots, each without a process, and no service.
 */
smlm_peers_t	*smlm_app_peers(const smlm_app_layout_t *l, void *normal,
    uint32_t slots);

/*
 * The timer entries that each process of class c has: one for each of its
 * registration slots, and then one for the wait it is in, a receive's deadline
 * or a sleep, which a process without a mailbox can be in too.
 */
static inline uint32_t
smlm_class_timers(const smlm_class_t *c)
{
	return (c->registrations + 1);
}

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
