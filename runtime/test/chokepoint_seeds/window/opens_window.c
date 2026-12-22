/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A seeded fault: a step that opens a window in the middle of a call. */

#include "window.h"

struct window	smlm_fuel_window_open(unsigned quantum);
void		reopen(struct window *w, unsigned quantum);

void
reopen(struct window *w, unsigned quantum)
{
	*w = smlm_fuel_window_open(quantum);
}
