/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fault record of an M-profile port (fault.c): the entry its vector
 * table names for every exception the port does not serve, which moves to
 * the fault handler's own stack and writes the record as lines of the
 * run format.  The port gives fault_port.h, which includes CMSIS-Core for
 * its device and names four symbols of its linker script:
 *
 *   SMLM_FAULT_STACK_LIMIT, SMLM_FAULT_STACK_TOP   the handler's stack
 *   SMLM_FAULT_MAIN_LIMIT, SMLM_FAULT_MAIN_TOP     the main stack
 */

#ifndef SMLM_FAULT_H
#define	SMLM_FAULT_H

#include <stdbool.h>
#include <stdint.h>

/* ---- what the port gives, on the fault handler's stack ---- */

/*
 * begin ends a line the fault interrupted, so the record starts on one of
 * its own; say writes a line; end closes the result block, when one is
 * open, with the result faulted, which makes the record the run's result,
 * and waits.
 */
void			smlm_fault_begin(void);
void			smlm_fault_say(const char *line);
[[noreturn]] void	smlm_fault_end(void);

/* ---- what fault.c gives ---- */

/* The entry, for the vector table; the core alone enters it. */
void			smlm_hard_fault(void);

/*
 * The firmware's own lines of the record, before its end; none unless a
 * firmware defines it.
 */
void			smlm_fault_lines(void);

/*
 * The exception frame of a fault, as the handler may read it.  present is
 * false when the frame cannot be trusted: on another stack than the main
 * one, not wholly inside the main stack's linked range, or stacked while
 * a fault was recorded.  return_address_at is then meaningless.
 */
typedef struct smlm_fault_frame {
	bool		present;
	uintptr_t	return_address_at;
} smlm_fault_frame_t;

/*
 * The check, pure: sp and exc_return as the handler found them, the
 * configurable fault status, and the main stack's range [stack_limit,
 * stack_top).
 */
smlm_fault_frame_t	smlm_fault_frame(uintptr_t sp, uint32_t exc_return,
			    uint32_t cfsr, uintptr_t stack_limit,
			    uintptr_t stack_top);

#endif /* SMLM_FAULT_H */
