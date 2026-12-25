/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The registration slots of a process: registrations.h.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "mailbox.h"
#include "registrations.h"
#include "smlm_image.h"

static_assert(sizeof(smlm_registration_t) == 32,
    "the state of a slot takes 32 bytes on every target");
static_assert(SMLM_IMAGE_GREATEST_MESSAGE_LIMIT <=
    UINT16_MAX - SMLM_IMAGE_WORD_BYTES, "a slot holds the length of a message");

static uint32_t	room_of(uint32_t limit);
static uint32_t	stride_of(const smlm_registrations_t *r);
static uint32_t	next_token(const smlm_registrations_t *r, uint32_t token);
static uint32_t	named(const smlm_registrations_t *r, uint32_t token);
static void	issue(smlm_registrations_t *r, uint32_t slot);
static uint8_t	*message_of(const smlm_registrations_t *r, uint32_t slot);
static uint32_t	winner(const smlm_registrations_t *r, uint32_t node);
static uint32_t	lowest_free(const smlm_registrations_t *r);
static void	play(smlm_registrations_t *r, uint32_t slot);
static void	end(smlm_registrations_t *r, uint32_t slot);

uint64_t
smlm_registrations_bytes(uint32_t count, uint32_t limit)
{
	return ((uint64_t)count * (sizeof(smlm_registration_t) +
	    room_of(limit)));
}

void
smlm_registrations_init(smlm_registrations_t *r, void *at, uint32_t count,
    uint32_t limit)
{
	*r = (smlm_registrations_t){
	    .slots = at,
	    .count = count,
	    .room = room_of(limit),
	};
	for (uint32_t i = 0; i < count; i++)
		r->slots[i] = (smlm_registration_t){ .token = i };
	for (uint32_t m = count; m-- > 1;) {
		const uint32_t left = winner(r, 2 * m);
		const uint32_t right = winner(r, 2 * m + 1);

		r->slots[m].lowest = (uint16_t)(left < right ? left : right);
	}
}

uint8_t *
smlm_registrations_offer(const smlm_registrations_t *r, uint32_t bytes)
{
	const uint32_t slot = lowest_free(r);

	if (slot == SMLM_REGISTRATION_NONE || bytes > r->room)
		return (NULL);
	return (message_of(r, slot));
}

uint32_t
smlm_registrations_open(smlm_registrations_t *r, uint32_t bytes,
    uint64_t period)
{
	const uint32_t slot = lowest_free(r);
	smlm_registration_t *s;

	/* Not reached: an offer gave the place of the message. */
	if (slot == SMLM_REGISTRATION_NONE || bytes > r->room)
		__builtin_trap();
	s = &r->slots[slot];
	s->period = period;
	s->bytes = (uint16_t)bytes;
	s->target = false;
	s->watched = 0;
	issue(r, slot);
	return (slot);
}

uint32_t
smlm_registrations_watch(smlm_registrations_t *r, uint32_t slot,
    uint32_t device, const uint8_t *record, uint32_t bytes)
{
	smlm_registration_t *s;

	/* Not reached: a process has at most 255 devices. */
	if (device >= UINT8_MAX)
		__builtin_trap();
	if (bytes > r->room)
		return (SMLM_REGISTRATION_NONE);
#ifndef SMLM_REGISTRATIONS_SEED_WATCH_BESIDE
	/* Seeded fault: without this, a second watch needs a slot of its own. */
	if (slot != SMLM_REGISTRATION_NONE)
		end(r, slot);
	else
#endif
		slot = lowest_free(r);
	if (slot == SMLM_REGISTRATION_NONE)
		return (slot);
	s = &r->slots[slot];
	__builtin_memcpy(message_of(r, slot), record, bytes);
	s->period = 0;
	s->bytes = (uint16_t)bytes;
	s->target = false;
	s->watched = (uint8_t)(device + 1);
	issue(r, slot);
	return (slot);
}

uint32_t
smlm_registrations_expect(smlm_registrations_t *r, uint64_t serial)
{
	const uint32_t slot = lowest_free(r);
	smlm_registration_t *s;

	if (slot == SMLM_REGISTRATION_NONE)
		return (slot);
	s = &r->slots[slot];
	s->period = 0;
	s->bytes = 0;
	s->target = true;
	s->watched = 0;
	s->serial = serial;
	issue(r, slot);
	return (slot);
}

bool
smlm_registrations_answer(smlm_registrations_t *r, smlm_mailbox_t *m,
    uint32_t slot, uint64_t serial, const uint8_t *record, uint32_t bytes,
    uint64_t arrival)
{
	smlm_registration_t *s;

	if (slot >= r->count)
		return (false);
	s = &r->slots[slot];
	if (!s->open)
		return (false);
#ifndef SMLM_REGISTRATIONS_SEED_ANY_KIND
	/* Seeded fault: without this, a late reply fires a timer. */
	if (!s->target)
		return (false);
#endif
#ifndef SMLM_REGISTRATIONS_SEED_ANSWERED_WAITS
	/* Seeded fault: without this, an arrival passes for a serial. */
	if (s->firings != 0)
		return (false);
#endif
#ifndef SMLM_REGISTRATIONS_SEED_ANY_SERIAL
	/* Seeded fault: without this, a late reply answers a later target. */
	if (s->serial != serial)
		return (false);
#else
	(void)serial;
#endif
	/* Not reached: the walk of the reply holds to the app's limit. */
	if (bytes > r->room)
		__builtin_trap();
	__builtin_memcpy(message_of(r, slot), record, bytes);
	s->bytes = (uint16_t)bytes;
	return (smlm_registrations_fire(r, m, slot, 1, arrival));
}

bool
smlm_registrations_fire(smlm_registrations_t *r, smlm_mailbox_t *m,
    uint32_t slot, uint64_t firings, uint64_t arrival)
{
	smlm_registration_t *s;

	if (slot >= r->count || !r->slots[slot].open)
		return (false);
	s = &r->slots[slot];
	if (s->firings == 0)
		s->arrival = arrival;
#ifdef SMLM_REGISTRATIONS_SEED_FIRING_LOST
	/* Seeded fault: a pending registration counts no more firings. */
	if (s->firings != 0)
		return (true);
#endif
	s->firings = firings < SMLM_FIRINGS_MAX - s->firings ?
	    s->firings + (uint32_t)firings : SMLM_FIRINGS_MAX;
	if (!s->marked) {
		/* Not reached: no other marker is of this slot. */
		if (!smlm_mailbox_mark(m, slot))
			__builtin_trap();
		s->marked = true;
	}
	return (true);
}

uint32_t
smlm_registrations_cancel(smlm_registrations_t *r, uint32_t token)
{
	const uint32_t slot = named(r, token);

	if (slot != SMLM_REGISTRATION_NONE)
		end(r, slot);
	return (slot);
}

void
smlm_registrations_close(smlm_registrations_t *r, uint32_t token)
{
	const uint32_t slot = named(r, token);

	if (slot == SMLM_REGISTRATION_NONE)
		return;
#ifndef SMLM_REGISTRATIONS_SEED_CLOSES_ANY
	/* Seeded fault: without this, a timeout ends a timer. */
	if (!r->slots[slot].target)
		return;
#endif
	end(r, slot);
}

bool
smlm_registrations_clear(smlm_registrations_t *r, uint32_t slot)
{
	smlm_registration_t *s = &r->slots[slot];
#ifndef SMLM_REGISTRATIONS_SEED_DEAD_COUNTED
	const bool pending = s->firings != 0;
#else
	/* Seeded fault: a canceled firing counts among what is lost. */
	const bool pending = s->marked;
#endif

	s->marked = false;
	if (s->open)
		end(r, slot);
	return (pending);
}

bool
smlm_registrations_firing(const smlm_registrations_t *r, uint32_t slot,
    smlm_firing_t *firing)
{
	const smlm_registration_t *s = &r->slots[slot];

	if (s->firings == 0)
		return (false);
	*firing = (smlm_firing_t){
	    .record = {
		.first = message_of(r, slot),
		.second = message_of(r, slot),
		.first_bytes = r->room,
		.bytes = s->bytes,
	    },
	    .token = s->token,
	    .missed = s->firings - 1,
	    .reply = s->target,
	    .watch = s->watched != 0,
	};
	return (true);
}

void
smlm_registrations_take(smlm_registrations_t *r, smlm_mailbox_t *m,
    uint32_t slot)
{
	smlm_registration_t *s = &r->slots[slot];
	const bool pending = s->firings != 0;

#ifdef SMLM_REGISTRATIONS_SEED_DEAD_STAYS
	/* Seeded fault: a dead marker stays at the head. */
	if (!pending)
		return;
#endif
	smlm_mailbox_remove(m);
	s->marked = false;
	s->firings = 0;
#ifndef SMLM_REGISTRATIONS_SEED_ONCE_STAYS
	/* Seeded fault: without this, a slot that fired once is never free. */
	if (pending && s->period == 0 && s->watched == 0)
		end(r, slot);
#else
	(void)pending;
#endif
}

/* The bytes that a slot has for a message, in whole words. */
static uint32_t
room_of(uint32_t limit)
{
	return ((limit + SMLM_IMAGE_WORD_BYTES - 1) / SMLM_IMAGE_WORD_BYTES *
	    SMLM_IMAGE_WORD_BYTES);
}

/* The least power of two that is no less than the slots. */
static uint32_t
stride_of(const smlm_registrations_t *r)
{
	return (r->count <= 1 ? 1 :
	    UINT32_C(1) << (32 - __builtin_clz(r->count - 1)));
}

/* The token that the slot of token issues next: the next of its generations. */
static uint32_t
next_token(const smlm_registrations_t *r, uint32_t token)
{
	const uint32_t stride = stride_of(r);
	const uint32_t next = token + stride;

#ifdef SMLM_REGISTRATIONS_SEED_TOKEN_KEPT
	/* Seeded fault: a slot issues one token again and again. */
	if (token >= stride)
		return (token);
#endif
	/* Below the stride it has generation zero, which names nothing. */
	return (next >= stride ? next : next + stride);
}

/* The slot of the registration that token names, or SMLM_REGISTRATION_NONE. */
static uint32_t
named(const smlm_registrations_t *r, uint32_t token)
{
	const uint32_t slot = token & (stride_of(r) - 1);

	return (slot < r->count && r->slots[slot].open &&
	    r->slots[slot].token == token ? slot : SMLM_REGISTRATION_NONE);
}

/* Takes slot, which is free, and gives it its next token. */
static void
issue(smlm_registrations_t *r, uint32_t slot)
{
	smlm_registration_t *s = &r->slots[slot];

	s->token = next_token(r, s->token);
	s->open = true;
	play(r, slot);
}

/* The bytes of the message of slot. */
static uint8_t *
message_of(const smlm_registrations_t *r, uint32_t slot)
{
	return ((uint8_t *)&r->slots[r->count] + (size_t)slot * r->room);
}

/* The lowest free slot below node, or SMLM_REGISTRATION_NONE. */
static uint32_t
winner(const smlm_registrations_t *r, uint32_t node)
{
	if (node < r->count)
		return (r->slots[node].lowest);
	return (r->slots[node - r->count].open ? SMLM_REGISTRATION_NONE :
	    node - r->count);
}

/* The lowest free slot, or SMLM_REGISTRATION_NONE. */
static uint32_t
lowest_free(const smlm_registrations_t *r)
{
	return (r->count == 0 ? SMLM_REGISTRATION_NONE : winner(r, 1));
}

/* Plays again the matches between slot, just taken or freed, and the top. */
static void
play(smlm_registrations_t *r, uint32_t slot)
{
	for (uint32_t m = (r->count + slot) / 2; m >= 1; m /= 2) {
		const uint32_t left = winner(r, 2 * m);
		const uint32_t right = winner(r, 2 * m + 1);

#ifdef SMLM_REGISTRATIONS_COUNTED
		smlm_registrations_matches++;
#endif
		r->slots[m].lowest = (uint16_t)(left < right ? left : right);
	}
}

/* Ends the registration of slot; its marker, if it has one, stays. */
static void
end(smlm_registrations_t *r, uint32_t slot)
{
#ifndef SMLM_REGISTRATIONS_SEED_CANCELED_LIVE
	/* Seeded fault: without this, a canceled firing is delivered. */
	r->slots[slot].firings = 0;
#endif
	r->slots[slot].open = false;
	play(r, slot);
}

bool
smlm_registrations_oldest_item(const smlm_registrations_t *r,
    const smlm_mailbox_t *m, uint64_t *arrival)
{
	uint64_t oldest = UINT64_MAX, message;
	bool waits = false;

	for (uint32_t i = 0; i < r->count; i++) {
		const smlm_registration_t *s = &r->slots[i];

		if (s->firings == 0)
			continue;
#ifdef SMLM_REGISTRATIONS_SEED_AGE_OF_MESSAGES
		/* Seeded fault: only messages have an age. */
		continue;
#endif
		waits = true;
		if (s->arrival < oldest)
			oldest = s->arrival;
	}
	if (smlm_mailbox_oldest_message(m, &message)) {
		waits = true;
		if (message < oldest)
			oldest = message;
	}
	if (waits)
		*arrival = oldest;
	return (waits);
}
