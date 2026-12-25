/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The registration slots of a process: what has asked to deliver a message to
 * the process itself later, once or again and again, each with the message,
 * which is encoded when the slot is taken and never again.
 *
 * A registration is named by its token, a word: its slot in the bits that the
 * slots of the class need, and above them the slot's generation, which each
 * registration raises and which passes over zero when it comes round.  A token
 * is a word of a program, so it may be any word, and one that names no
 * registration, an ended one of the same slot among them, changes nothing.
 *
 * What a registration waits for fires it.  The first firing puts the marker of
 * the slot in the ring of the process's mailbox, and each one that comes before
 * the delivery adds to its count.  A registration that ends before its delivery
 * leaves its marker where it stands, dead: the slot's next registration takes
 * it over when it fires, and otherwise it goes when it reaches the head.  So a
 * slot has one marker at most, and the word set aside for it always holds it.
 *
 * A reply target is a registration without a message, which waits for one: the
 * first reply that names its serial brings the message and fires it, and no
 * other does.  The serials are the caller's, who never gives one twice.
 *
 * The free slots are played off in pairs, as in a tournament whose winner is
 * the lowest of them, so taking a slot and freeing one cost at most the
 * logarithm to base two, rounded up, of the slots of the class.  A firing, a
 * delivery and the lookup of a token are constant work, and nothing here grows
 * with the firings.
 *
 * A watch of a device fires again and again too, but at no time of its own, and
 * keeps the device's word for whoever ends it.
 *
 * Nothing here reads a clock, wakes a process or knows when a registration is
 * due.
 *
 * SMLM_REGISTRATIONS_SEED_TOKEN_KEPT, SMLM_REGISTRATIONS_SEED_FIRING_LOST,
 * SMLM_REGISTRATIONS_SEED_ONCE_STAYS, SMLM_REGISTRATIONS_SEED_DEAD_STAYS,
 * SMLM_REGISTRATIONS_SEED_CANCELED_LIVE, SMLM_REGISTRATIONS_SEED_ANY_SERIAL,
 * SMLM_REGISTRATIONS_SEED_ANY_KIND, SMLM_REGISTRATIONS_SEED_ANSWERED_WAITS,
 * SMLM_REGISTRATIONS_SEED_CLOSES_ANY and SMLM_REGISTRATIONS_SEED_AGE_OF_MESSAGES
 * plant a fault that the tests must catch.
 */

#ifndef SMLM_REGISTRATIONS_H
#define SMLM_REGISTRATIONS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "mailbox.h"
#include "message_decode.h"

typedef struct smlm_firing smlm_firing_t;
typedef struct smlm_registration smlm_registration_t;
typedef struct smlm_registrations smlm_registrations_t;

/* The number of no slot, past every slot of a class. */
#define SMLM_REGISTRATION_NONE	UINT32_C(0xffff)

/* The firings that a delivery stands for at most: one beyond an int. */
#define SMLM_FIRINGS_MAX	(UINT32_C(1) << 31)

/*
 * A slot.  token is the last that it issued, its own number before the first.
 * firings counts those that no delivery has taken, so the registration is
 * pending while it is not zero, and arrival is then the time of the first.
 */
struct smlm_registration {
	union {
		uint64_t	arrival;
		uint64_t	serial;		/* of a target that waits */
	};
	uint64_t	period;		/* 0 where it fires once */
	uint32_t	token;
	uint32_t	firings;
	uint16_t	bytes;		/* of its message */
	uint16_t	lowest;		/* the winner of its match */
	bool		open;		/* it holds a registration */
	bool		marked;		/* its marker is in the ring */
	bool		target;		/* it is a reply target */
	uint8_t		watched;	/* one more than a watch's device, or 0 */
};

/*
 * The slots of a process, and behind them their messages, room bytes for each.
 * Match m, from 1 to count - 1, is between the winners of nodes 2m and 2m + 1,
 * where node count + i is slot i itself.  A set whose fields are all zero has
 * no slot.
 */
struct smlm_registrations {
	smlm_registration_t	*slots;
	uint32_t		 count;		/* at most 65535 */
	uint32_t		 room;
};

/*
 * The bytes of count slots, at most 65535, for messages of at most limit bytes,
 * itself at most SMLM_IMAGE_GREATEST_MESSAGE_LIMIT, in memory aligned for a
 * slot.
 */
uint64_t	smlm_registrations_bytes(uint32_t count, uint32_t limit);

/* count free slots in smlm_registrations_bytes(count, limit) bytes at at. */
void		smlm_registrations_init(smlm_registrations_t *r, void *at,
    uint32_t count, uint32_t limit);

/*
 * Where the encoding of a message of bytes bytes goes, in one piece: into the
 * lowest free slot.  NULL, where every slot is taken or the message is larger
 * than a slot holds.  It takes nothing: smlm_registrations_open() does, once
 * every byte has been written, and between the two nothing else may be done to
 * the slots.
 */
[[nodiscard]] uint8_t	*smlm_registrations_offer(const smlm_registrations_t *r,
    uint32_t bytes);

/*
 * Makes the message written to the place of the last offer a registration,
 * which fires every period ticks, or once where that is 0.  Returns its slot,
 * whose token is then the registration's.
 */
uint32_t	smlm_registrations_open(smlm_registrations_t *r, uint32_t bytes,
    uint64_t period);

/*
 * Makes the bytes bytes at record a registration that fires until it is ended:
 * the watch of the device of word device, below 255.  It goes into slot, whose
 * registration it ends, or for SMLM_REGISTRATION_NONE into the lowest free one.
 * Returns its slot, whose token is then the registration's, or
 * SMLM_REGISTRATION_NONE, changing nothing, where every slot is taken or the
 * message is larger than a slot holds.
 */
[[nodiscard]] uint32_t	smlm_registrations_watch(smlm_registrations_t *r,
    uint32_t slot, uint32_t device, const uint8_t *record, uint32_t bytes);

/*
 * The word of the device that the last registration in slot, below count,
 * watched, whether that has ended or not, or SMLM_REGISTRATION_NONE for one
 * that was no watch.
 */
static inline uint32_t
smlm_registrations_watched(const smlm_registrations_t *r, uint32_t slot)
{
	return (r->slots[slot].watched != 0 ? r->slots[slot].watched - 1u :
	    SMLM_REGISTRATION_NONE);
}

/*
 * Opens a reply target in the lowest free slot, which waits for the reply that
 * names serial.  Returns its slot, whose token is then the target's, or
 * SMLM_REGISTRATION_NONE, changing nothing, where every slot is taken.
 */
[[nodiscard]] uint32_t	smlm_registrations_expect(smlm_registrations_t *r,
    uint64_t serial);

/*
 * Answers the reply target of serial that waits in slot, any word, with the
 * bytes bytes at record, at most what a slot holds: they are its message, and it
 * fires as smlm_registrations_fire() does, once.  Returns false, changing
 * nothing, where no such target waits there.
 */
[[nodiscard]] bool	smlm_registrations_answer(smlm_registrations_t *r,
    smlm_mailbox_t *m, uint32_t slot, uint64_t serial, const uint8_t *record,
    uint32_t bytes, uint64_t arrival);

/*
 * Ends the reply target that token names, whose slot can be taken again at once.
 * Changes nothing for any other word, the token of another registration among
 * them.
 */
void		smlm_registrations_close(smlm_registrations_t *r,
    uint32_t token);

/*
 * Adds firings, at least one, to the registration in slot, any word, and puts
 * its marker in the ring m where none stands for the slot.  Returns true, or
 * false, changing nothing, where no registration is in the slot.  arrival is
 * the engine's clock value.
 */
bool		smlm_registrations_fire(smlm_registrations_t *r,
    smlm_mailbox_t *m, uint32_t slot, uint64_t firings, uint64_t arrival);

/*
 * Ends the registration that token names and returns its slot, which can be
 * taken again at once; a firing not yet delivered is dropped.  Returns
 * SMLM_REGISTRATION_NONE, changing nothing, for any other word.
 */
uint32_t	smlm_registrations_cancel(smlm_registrations_t *r,
    uint32_t token);

/*
 * What a pending registration delivers: its message, whose bytes are the
 * slot's own, good until the slot is taken again, its token, how many firings
 * the delivery stands for beyond the first, at most the greatest int, and
 * whether it is the answer to a reply target or a watch's.
 */
struct smlm_firing {
	smlm_record_t	record;
	uint32_t	token;
	uint32_t	missed;
	bool		reply;
	bool		watch;
};

/*
 * Fills *firing for the marker of slot, a slot of the process.  False, with
 * *firing unchanged, for a dead marker, which delivers nothing.
 */
[[nodiscard]] bool	smlm_registrations_firing(const smlm_registrations_t *r,
    uint32_t slot, smlm_firing_t *firing);

/*
 * Removes the marker of slot, which stands at the head of the ring m, and with
 * it the firings that it stood for: they are delivered, and a registration that
 * fires once has ended.
 */
void		smlm_registrations_take(smlm_registrations_t *r,
    smlm_mailbox_t *m, uint32_t slot);

/*
 * Whether an item waits in the ring m of the process, a message or a pending
 * registration, and if so in *arrival the time of the oldest: its arrival, or
 * the firing that made the registration pending, wherever its marker lies.  The
 * marker of an ended registration is no item.  It reads each slot once, and the
 * ring up to its first message.
 */
[[nodiscard]] bool	smlm_registrations_oldest_item(
    const smlm_registrations_t *r, const smlm_mailbox_t *m, uint64_t *arrival);

/* The token of the registration in slot. */
static inline uint32_t
smlm_registrations_token(const smlm_registrations_t *r, uint32_t slot)
{
	return (r->slots[slot].token);
}

/* The ticks after which the registration in slot fires again, 0 for never. */
static inline uint64_t
smlm_registrations_period(const smlm_registrations_t *r, uint32_t slot)
{
	return (r->slots[slot].period);
}

/*
 * Clears slot, below count, of a process that has ended, whose ring is emptied
 * with it: it is free, and has neither a firing nor a marker.  True where a
 * firing or an answer waited there, which nobody takes any more.  It plays the
 * matches of the slot, as taking it did.
 */
bool		smlm_registrations_clear(smlm_registrations_t *r, uint32_t slot);

#ifdef SMLM_REGISTRATIONS_COUNTED
/* The matches played, in a counting build; the test defines and clears it. */
extern uint32_t smlm_registrations_matches;
#endif

#endif /* !SMLM_REGISTRATIONS_H */
