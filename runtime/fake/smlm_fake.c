/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The fake driver: smlm_fake.h. */

#include <stddef.h>
#include <stdint.h>

#include "smlm_fake.h"

static void
tell(const smlm_fake_t *fake, const smlm_fake_event_t *event)
{
	if (fake->log != NULL)
		fake->log(fake->ctx, event);
}

uint64_t
smlm_fake_call(void *state, uint32_t operation, uint32_t first,
    uint32_t second, uint32_t third)
{
	smlm_fake_t *fake = state;
	smlm_fake_event_t event = { .fake = fake, .operation = operation,
	    .arguments = { first, second, third } };

	if (fake->taken < fake->steps &&
	    fake->script[fake->taken].operation == operation) {
		event.answer = fake->script[fake->taken++].words;
	} else {
		event.stray = 1;
		if (fake->strays < UINT32_MAX)
			fake->strays++;
	}
	tell(fake, &event);
	return (event.answer);
}

void
smlm_fake_reset(void *state)
{
	const smlm_fake_event_t event = { .fake = state,
	    .operation = SMLM_FAKE_RESET };

	tell(state, &event);
}

void
smlm_fake_configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	(void)strings;
	const smlm_fake_event_t event = { .fake = state,
	    .operation = SMLM_FAKE_CONFIGURE, .arguments = { end } };

	(void)parameters;
	tell(state, &event);
}
