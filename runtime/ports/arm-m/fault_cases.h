/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The faults a port's test firmware provokes, one per build
 * (SMLM_FAULT_CASE_<name>), for the record the port then writes:
 *
 *   undefined    a permanently undefined instruction at the label
 *                smlm_fault_undefined, whose address the record names;
 *   outside      the same instruction with the main stack pointer, and its
 *                limit, moved into a buffer outside the main stack, so the
 *                record says the frame is missing;
 *   stack_limit  the stack moved into a buffer whose lowest bytes are a
 *                guard below the stack's limit, and lowered past the guard:
 *                the limit faults first and the record says the guard is
 *                intact.  Built with SMLM_FAULT_SEED_NO_STACK_LIMIT, the
 *                limit register is cleared instead, and the overrun writes
 *                over the guard and returns;
 *   loop_store   a word stored into the code that runs from RAM, once a
 *                function there has run; the record names its address;
 *   data_run     that function's code copied into data and called there.
 *                Both return where RAM's access is not set.
 */

#ifndef SMLM_FAULT_CASES_H
#define	SMLM_FAULT_CASES_H

/* Provokes the fault, inside the run's block; a return is a failure. */
void	smlm_fault_provoke(void);

#endif /* SMLM_FAULT_CASES_H */
