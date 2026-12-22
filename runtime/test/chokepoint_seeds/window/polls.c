/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A seeded fault: a step that polls by itself. */

#include <stdbool.h>

#include "window.h"

bool	smlm_stop_poll(const void *reader, unsigned in_call);
bool	polled(const void *reader);

bool
polled(const void *reader)
{
	return (smlm_stop_poll(reader, 0));
}
