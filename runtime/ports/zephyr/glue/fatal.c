/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The kernel's hook for a fatal error: an exception, a stack overrun, a failed
 * assertion of Zephyr's.  It never returns, since the kernel would then end
 * the faulting thread alone and run on: the whole firmware has failed, and
 * stays halted until a reset.
 */

#include <zephyr/fatal.h>
#include <zephyr/kernel.h>

#include "smlm_zephyr.h"

/*
 * The status bits of a stacking that failed, in which case the frame's words
 * were never written: a memory or bus fault while stacking, or the overrun of
 * a stack's limit.
 */
#define	SMLM_ZEPHYR_STACKING_FAILED	(1u << 4 | 1u << 12 | 1u << 20)

/*
 * The kernel takes a snapshot of the fault status for an exception of the
 * core alone, which sets a bit of it; for an error that code raised the words
 * are zero, and there is no status to give.
 */
static smlm_zephyr_fault_t
fault_of(unsigned int reason, const struct arch_esf *esf)
{
	smlm_zephyr_fault_t fault = { .reason = reason };

	if (esf == NULL)
		return (fault);
	fault.cfsr = esf->extra_info.cfsr;
	fault.hfsr = esf->extra_info.hfsr;
	fault.mmfar = esf->extra_info.mmfar;
	fault.bfar = esf->extra_info.bfar;
	fault.status = (fault.cfsr | fault.hfsr) != 0;
	fault.frame = (fault.cfsr & SMLM_ZEPHYR_STACKING_FAILED) == 0;
	fault.pc = esf->basic.pc;
	fault.lr = esf->basic.lr;
	fault.xpsr = esf->basic.xpsr;
	return (fault);
}

void
k_sys_fatal_error_handler(unsigned int reason, const struct arch_esf *esf)
{
	static bool entered;

	/*
	 * A fault in the record itself ends it.  After a hard fault the core
	 * takes no other: it locks up, which resets the chip.
	 */
	if (!entered) {
		smlm_zephyr_fault_t fault = fault_of(reason, esf);

		entered = true;
		smlm_zephyr_fault_record(&fault);
	}
	k_fatal_halt(reason);
}
