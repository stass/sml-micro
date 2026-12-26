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

/* Whether the script's next step is of the operation. */
static int
foreseen(const smlm_fake_t *fake, uint32_t operation)
{
	return (fake->taken < fake->steps &&
	    fake->script[fake->taken].operation == operation);
}

static void
count_stray(smlm_fake_t *fake, smlm_fake_event_t *event)
{
	event->stray = 1;
	if (fake->strays < UINT32_MAX)
		fake->strays++;
}

uint64_t
smlm_fake_call(void *state, uint32_t operation, uint32_t first,
    uint32_t second, uint32_t third)
{
	smlm_fake_t *fake = state;
	smlm_fake_event_t event = { .fake = fake, .operation = operation,
	    .arguments = { first, second, third } };

	if (foreseen(fake, operation))
		event.answer = fake->script[fake->taken++].words;
	else
		count_stray(fake, &event);
	tell(fake, &event);
	return (event.answer);
}

uint64_t
smlm_fake_open(void *state, uint32_t operation, uint32_t declined,
    uint32_t first, uint32_t second, uint32_t third, smlm_lent_t *lent)
{
	smlm_fake_t *fake = state;
	smlm_fake_event_t event = { .fake = fake, .operation = operation,
	    .arguments = { first, second, third } };
	const smlm_fake_answer_t *step = NULL;

	if (foreseen(fake, operation))
		step = &fake->script[fake->taken];
	if (step == NULL || ((uint32_t)step->words == 0 && fake->lends != 0)) {
		event.answer = declined;
		count_stray(fake, &event);
	} else {
		fake->taken++;
		event.answer = step->words;
		if ((uint32_t)step->words == 0) {
			fake->lends = 1;
			fake->lent = event.lent = *lent = step->lent;
		}
	}
	tell(fake, &event);
	return (event.answer);
}

/* What was lent is back, as the event tells with it. */
static void
take_back(smlm_fake_t *fake, smlm_fake_event_t *event)
{
	if (fake->lends == 0)
		count_stray(fake, event);
	event->lent = fake->lent;
	fake->lends = 0;
	fake->lent = (smlm_lent_t){ .length = 0 };
	tell(fake, event);
}

void
smlm_fake_close(void *state, uint32_t count)
{
	smlm_fake_event_t event = { .fake = state,
	    .operation = SMLM_FAKE_CLOSE, .arguments = { count } };

	take_back(state, &event);
}

void
smlm_fake_discard(void *state)
{
	smlm_fake_event_t event = { .fake = state,
	    .operation = SMLM_FAKE_DISCARD };

	take_back(state, &event);
}

void
smlm_fake_reset(void *state)
{
	smlm_fake_t *fake = state;
	const smlm_fake_event_t event = { .fake = fake,
	    .operation = SMLM_FAKE_RESET };

	fake->lends = 0;
	fake->lent = (smlm_lent_t){ .length = 0 };
	tell(fake, &event);
}

void
smlm_fake_configure(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end)
{
	const smlm_fake_event_t event = { .fake = state,
	    .operation = SMLM_FAKE_CONFIGURE, .arguments = { end } };

	(void)parameters;
	(void)strings;
	tell(state, &event);
}
