/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root-map check of the host tests: a shadow of a process's stack
 * that runs the process one step at a time and checks every frame's root
 * map at each collection against what the steps wrote.  It is test code
 * only: the runtime holds no shadow state and no hook for one, and the
 * shadow drives the process through the interpreter's ordinary entry,
 * reading its PC and frame base between steps.
 *
 * For each word of the stack the shadow keeps the kind of value the step
 * that last wrote it wrote, derived from that step's instruction alone:
 * the slots each operand writes, from the operand roles of the generated
 * instruction tables; a reference where the step is a creation or loads a
 * field or element its shape marks as a reference; the source's kind for
 * MOV and for the words a return or a tail call moves; a constant for LI
 * and LIH, which build numbers and also null and image references; a
 * scalar for every other write.  It never reads a root map to decide a kind.
 *
 * When a step begins a collection, the frames are those the collector
 * walks: the top frame at its collection point, bounded by its function's
 * frame size, and each frame below at its call's continuation, bounded by
 * its call's record slot.  For each slot of each frame below its bound
 * the check compares the map with the shadow:
 *
 *  - a listed slot whose last write was a scalar is a map that would have
 *    the collector take a number for a reference: reported at once;
 *  - an unlisted slot whose last write was a reference and whose word
 *    names an object of the heap is left stale by the collection, which
 *    may move or free that object; it is reported when a later step reads
 *    the slot before one writes it, since only a read shows the slot was
 *    live.  A slot never read again was dead, and its omission is right.
 *
 * A step's reads are the slots its operand roles read: the counted words
 * of a return or a tail call, the closure slot of a closure call, the
 * element slots of an element store, and otherwise the role's read count
 * from the operand.  A creation's inputs beyond its first slot are not
 * counted as reads, so a stale input there goes unreported here; the
 * differential runner's comparison of results stands behind it.
 *
 * The code must be admitted without advances, so that each call of the
 * interpreter with the fuel of one step commits at most one step.
 */

#ifndef SMLM_SHADOW_H
#define SMLM_SHADOW_H

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#include "interp.h"

/* The kind of value a stack word holds, by the step that last wrote it. */
typedef enum smlm_shadow_kind {
	SMLM_SHADOW_UNWRITTEN = 0,
	SMLM_SHADOW_SCALAR,
	SMLM_SHADOW_CONSTANT,
	SMLM_SHADOW_REFERENCE,
} smlm_shadow_kind_t;

/*
 * The shadow of one stack word: its kind and, while it is stale, the frame
 * slot and map that left it so.  The caller provides one per stack word,
 * zeroed.
 */
typedef struct smlm_shadow_word smlm_shadow_word_t;

struct smlm_shadow_word {
	uint8_t		kind;
	bool		stale;
	uint16_t	map_slot;
	uint32_t	map_function;
	uint32_t	map_pc;
};

/* What the check found: agreement, or the first disagreement. */
typedef enum smlm_shadow_finding {
	SMLM_SHADOW_AGREES = 0,
	SMLM_SHADOW_OMITTED_LIVE,
	SMLM_SHADOW_LISTED_SCALAR,
} smlm_shadow_finding_t;

/*
 * A disagreement: the function, PC and slot of the map that is wrong and,
 * for an omitted slot, the PC of the step that read it after the
 * collection.
 */
typedef struct smlm_shadow_report smlm_shadow_report_t;

struct smlm_shadow_report {
	smlm_shadow_finding_t	finding;
	uint32_t		function;
	uint32_t		pc;
	uint32_t		slot;
	uint32_t		read_pc;
};

/*
 * One checked run: the started process, its object memory and admitted
 * code, its stack of stack_words words with one shadow word each, and the
 * most fuel the run may spend.  In a build that names the strategies, a
 * run given pc_counts runs under the switch strategy and adds the
 * instructions it starts there (smlm_interpret_by); without, it runs under
 * the build's strategy and counts nothing.
 */
typedef struct smlm_shadow_run smlm_shadow_run_t;

struct smlm_shadow_run {
	smlm_process_t		*process;
	smlm_objects_t		*objects;
	const smlm_code_t	*code;
	const uint32_t		*stack;
	smlm_shadow_word_t	*words;
	uint32_t		 stack_words;
	uint32_t		 fuel_cap;
#ifdef SMLM_EVERY_DISPATCH
	smlm_pc_counts_t	*pc_counts;
#endif
};

/*
 * Runs the process one step at a time until it ends, the check finds a
 * disagreement or the run spends fuel_cap.  Returns the interpreter's
 * last call (OUT_OF_FUEL at the cap), the fuel spent in *spent and the
 * finding in *report; on a disagreement the run stops at the step that
 * showed it.
 */
smlm_call_t	smlm_shadow_check(const smlm_shadow_run_t *run, uint64_t *spent,
    smlm_shadow_report_t *report);

/* Writes one line naming a disagreement, without its newline. */
void		smlm_shadow_print(FILE *out, const smlm_shadow_report_t *report);

#endif /* !SMLM_SHADOW_H */
