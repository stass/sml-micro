/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A seeded fault: a step that removes an entry and leaves the source ready. */

struct timers;

void	remove_entry(struct timers *t);

void
remove_entry(struct timers *t)
{
	smlm_timers_set(t, 0, 0, ~0ull);
}
