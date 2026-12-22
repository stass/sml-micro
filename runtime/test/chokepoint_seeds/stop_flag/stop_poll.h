/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault: a poll that loads the flag twice, so that it may return
 * another value than the one it tested.
 */

#include <stdatomic.h>
#include <stdbool.h>

struct reader {
	const _Atomic unsigned	*flag_only;
};

static inline bool
poll(const struct reader *reader)
{
	if (atomic_load_explicit(reader->flag_only, memory_order_relaxed) == 0)
		return (false);
	return (atomic_load_explicit(reader->flag_only,
	    memory_order_relaxed) != 0);
}
