/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A seeded fault: a step that fills its window again without a poll. */

#include "window.h"

struct window	smlm_fuel_window_fill(unsigned left);
void		refill(struct window *w, unsigned left);

void
refill(struct window *w, unsigned left)
{
	*w = smlm_fuel_window_fill(left);
}
