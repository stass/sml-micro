/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of the stop flag of a caller that has no engine and so no
 * flag: the tests and the measurements that call the interpreter directly.
 */

#ifndef SMLM_UNSTOPPED_H
#define SMLM_UNSTOPPED_H

#include <stdbool.h>
#include <stddef.h>

#include "interp.h"
#include "units.h"

static inline bool
smlm_never_stopped(void *ctx, smlm_fuel_t spent)
{
	(void)ctx;
	(void)spent;
	return (false);
}

static const smlm_stop_reader_t smlm_unstopped = {
	.poll = smlm_never_stopped,
	.ctx = NULL,
};

#endif /* !SMLM_UNSTOPPED_H */
