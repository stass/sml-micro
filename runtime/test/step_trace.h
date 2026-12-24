/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The trace of a run that tools/avoidable-work reads: which steps did work
 * that an earlier step had done, or that nothing needed.  A step is one start
 * of an instruction and a call one activation of a function.  The bench
 * tracer gives step_trace_step() to the interpreter that counts, which calls
 * it as each instruction starts, before the instruction changes anything.
 *
 * Mistakes of the tracer and programs it does not follow end the process with
 * a diagnostic: the tracer is a tool of the host test build.
 */

#ifndef SMLM_STEP_TRACE_H
#define SMLM_STEP_TRACE_H

#include <stdint.h>

#include "admission.h"

/* The steps that a trace holds; a longer run is refused. */
#define	STEP_TRACE_STEPS	(UINT32_C(1) << 26)

/*
 * Starts the trace of a process that enters the code of units bytes, on the
 * stack of stack_words at stack, with a heap of heap_words.  The code and the
 * stack outlive the trace.
 */
void	step_trace_start(const smlm_code_t *code, uint32_t units,
    const uint32_t *stack, uint32_t stack_words, uint32_t heap_words);

/* The instruction at pc starts, with the slots of its function at slots. */
void	step_trace_step(uint32_t pc, const uint32_t *slots);

/* The process has ended: puts each traced step into its classes. */
void	step_trace_end(void);

/*
 * Prints, for each class in the order of step_trace.c, a space and how many
 * steps of the instruction at pc are in it.
 */
void	step_trace_print(uint32_t pc);

#endif /* !SMLM_STEP_TRACE_H */
