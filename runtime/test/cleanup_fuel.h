/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the end of a process adds to the fuel of its last step, for the tests
 * that count the fuel of a whole run.
 */

#ifndef CLEANUP_FUEL_H
#define CLEANUP_FUEL_H

#include "smlm_sched.h"

/* The cleanup of a process without a mailbox: its object memory. */
#define	CLEANUP_ALONE		SMLM_SCHED_CLEANUP_STEP

/*
 * That of one with a mailbox and slots registration slots, which left fewer
 * records in its ring than one unit takes out.
 */
#define	CLEANUP_FUEL(slots)	(((slots) + 2u) * SMLM_SCHED_CLEANUP_STEP)

#endif /* !CLEANUP_FUEL_H */
