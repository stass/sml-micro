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
	s->token = next_token(r, s->token);
	s->period = period;
	s->bytes = (uint16_t)bytes;
	s->open = true;
	play(r, slot);
	return (slot);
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
	const uint32_t slot = token & (stride_of(r) - 1);

	if (slot >= r->count || !r->slots[slot].open ||
	    r->slots[slot].token != token)
		return (SMLM_REGISTRATION_NONE);
	end(r, slot);
	return (slot);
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
	if (pending && s->period == 0)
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
