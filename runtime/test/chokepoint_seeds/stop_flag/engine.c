/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault: a reader of the stop flag that loads it twice, so that it
 * may return another value than the one it tested.
 */

#include <stdatomic.h>
#include <stdbool.h>

struct engine {
	_Atomic unsigned	stop_flag;
};

bool	stop_requested(struct engine *e);
void	request(struct engine *e);
void	consume(struct engine *e);

bool
stop_requested(struct engine *e)
{
	if (atomic_load_explicit(&e->stop_flag, memory_order_relaxed) == 0)
		return (false);
	return (atomic_load_explicit(&e->stop_flag, memory_order_relaxed) != 0);
}

void
request(struct engine *e)
{
	atomic_store_explicit(&e->stop_flag, 1, memory_order_relaxed);
}

void
consume(struct engine *e)
{
	atomic_exchange_explicit(&e->stop_flag, 0, memory_order_relaxed);
}
