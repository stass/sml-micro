/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A seeded fault: a source that takes fuel from the window by itself. */

#include "window.h"

void	debit(struct window *w);

void
debit(struct window *w)
{
	w->window_only -= 1;
}
