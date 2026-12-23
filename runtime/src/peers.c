/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A message from one process of an app to another: peers.h.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "codec.h"
#include "mailbox.h"
#include "message_decode.h"
#include "object.h"
#include "peers.h"
#include "period.h"
#include "registrations.h"
#include "scheduler.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "ticks.h"

static_assert(SMLM_ISA_ORIGIN_WORDS == 3, "the origin is three words");

#ifdef SMLM_PEERS_SEED_ROOM_RESERVED
enum { RESERVED = 4 };	/* words */
#endif

static smlm_inbox_t	*inbox_of(const smlm_process_slot_t *s,
    uint32_t descriptor);

void
smlm_peers_self(const smlm_peers_t *peers, uint32_t slot, uint32_t *to)
{
	to[0] = peers != NULL ? slot : 0;
	to[1] = peers != NULL ? peers->slots[slot].generation : 0;
}

void
smlm_peers_whereis(const smlm_peers_t *peers, uint32_t service, uint32_t *to)
{
	const smlm_process_slot_t *s = smlm_peer_of_service(peers, service);

	to[0] = s != NULL;
	to[1] = s != NULL ? (uint32_t)(s - peers->slots) : 0;
	to[2] = s != NULL ? s->generation : 0;
}

/* The end of a send whose walk was pending at place, or NULL. */
static smlm_sending_t
send_ends(smlm_objects_t *objects, const smlm_message_place_t *place,
    smlm_sending_t how)
{
	if (place != NULL)
		smlm_message_walk_end(objects);
	return (how);
}

/*
 * Copies the finished record into the ring of the process in to and wakes it,
 * or finds no room: the outcome of the send.
 */
static smlm_isa_send_outcome_t
commit(const smlm_peers_t *peers, const smlm_process_slot_t *to,
    const uint8_t *record, uint32_t bytes)
{
#ifdef SMLM_PEERS_SEED_PUBLISHED_EARLY
	/* Seeded fault: the record is published without its last byte. */
	bytes = bytes > 0 ? bytes - 1 : 0;
#endif
	if (!smlm_mailbox_append(&to->inbox->mailbox, record, bytes,
	    (uint16_t)peers->app, *peers->clock))
#ifndef SMLM_PEERS_SEED_OUTCOMES_EXCHANGED
		return (SMLM_ISA_SEND_OUTCOME_FULL);
#else
		/* Seeded fault: a full ring and no process change places. */
		return (SMLM_ISA_SEND_OUTCOME_CLOSED);
#endif
#ifndef SMLM_PEERS_SEED_NO_WAKE
	/* Seeded fault: without this, a process that waits never runs again. */
	(void)smlm_sched_wake(peers->sched, peers->app,
	    (uint32_t)(to - peers->slots));
#endif
	return (SMLM_ISA_SEND_OUTCOME_SENT);
}

/* The units of the commit of a record of bytes bytes. */
static uint32_t
commit_units(uint32_t bytes)
{
	return (SMLM_ISA_WALK_COMMIT + smlm_walk_copy_units(bytes));
}

/*
 * The seeded faults of a send of several steps, each in its first:
 * SMLM_PEERS_SEED_FOUND_ONCE keeps the receiver found there for the others,
 * SMLM_PEERS_SEED_ROOM_RESERVED takes room of its ring that the commit gives
 * back, SMLM_PEERS_SEED_FULL_FIRST answers full where the ring has no room for
 * another record of what is packed, and SMLM_PEERS_SEED_PUBLISHED_FIRST puts
 * that into the ring.
 */
smlm_sending_t
smlm_peers_send(const smlm_peers_t *peers, const smlm_process_slot_t *to,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *outcome)
{
	const smlm_owner_t owner = { .kind = SMLM_PENDING_MESSAGE, .pc = pc };
	const smlm_message_place_t *place;
	uint8_t *record;
	smlm_message_walk_t walk;
	smlm_packing_t packing;
	uint32_t bytes;

#ifdef SMLM_PEERS_SEED_FOUND_ONCE
	static const smlm_process_slot_t *found;

	(void)smlm_objects_packing_room(objects, owner, &place);
	if (place == NULL)
		found = to;
	to = found;
#endif
	if (to == NULL) {
#ifndef SMLM_PEERS_SEED_OUTCOMES_EXCHANGED
		*outcome = SMLM_ISA_SEND_OUTCOME_CLOSED;
#else
		*outcome = SMLM_ISA_SEND_OUTCOME_FULL;
#endif
		/* A process that is alone may have no object memory. */
		if (objects != NULL)
			smlm_message_walk_end(objects);
		return (SMLM_SENDING_DONE);
	}
	record = smlm_objects_packing_room(objects, owner, &place);
	/* Not reached: no send begins while an operation is pending. */
	if (record == NULL)
		__builtin_trap();
	if (inbox_of(to, descriptor) == NULL)
		return (send_ends(objects, place, SMLM_SENDING_BAD_MESSAGE));
	walk.units = SMLM_ISA_WALK_UNITS;
	/* Both processes are of one app, so the one limit is the app's. */
	packing = place != NULL ?
	    smlm_message_pack_next(&walk, objects, descriptor, place) :
	    smlm_message_pack_first(&walk, objects, descriptor, message,
	    SMLM_IMAGE_GREATEST_MESSAGE_LIMIT, record);
	switch (packing) {
	case SMLM_PACKED:
		bytes = (uint32_t)(walk.place.to - record);
		if (walk.units < commit_units(bytes))
			break;
#ifdef SMLM_PEERS_SEED_ROOM_RESERVED
		if (place != NULL)
			to->inbox->mailbox.area += RESERVED;
#endif
		*outcome = commit(peers, to, record, bytes);
		return (send_ends(objects, place, SMLM_SENDING_DONE));
	case SMLM_PACKING_GOES_ON:
		break;
	case SMLM_PACKING_BAD_MESSAGE:
		return (send_ends(objects, place, SMLM_SENDING_BAD_MESSAGE));
	case SMLM_PACKING_TOO_LARGE:
		*outcome = SMLM_ISA_SEND_OUTCOME_TOO_LARGE;
		return (send_ends(objects, place, SMLM_SENDING_DONE));
	}
#ifdef SMLM_PEERS_SEED_ROOM_RESERVED
	if (place == NULL)
		to->inbox->mailbox.area -= RESERVED;
#endif
#ifdef SMLM_PEERS_SEED_FULL_FIRST
	if (place == NULL && to->inbox->mailbox.messages > 0) {
		*outcome = SMLM_ISA_SEND_OUTCOME_FULL;
		return (SMLM_SENDING_DONE);
	}
#endif
#ifdef SMLM_PEERS_SEED_PUBLISHED_FIRST
	if (place == NULL)
		(void)commit(peers, to, record,
		    (uint32_t)(walk.place.to - record));
#endif
	smlm_message_walk_keep(objects, owner, &walk.place);
	return (SMLM_SENDING_GOES_ON);
}

bool
smlm_peers_pending(const smlm_peers_t *peers, uint32_t slot,
    uint32_t descriptor, uint32_t *bytes)
{
	const smlm_inbox_t *inbox = peers == NULL ? NULL :
	    inbox_of(&peers->slots[slot], descriptor);
	smlm_mailbox_head_t head;
	smlm_firing_t firing;

	if (inbox == NULL)
		return (false);
	switch (smlm_mailbox_head(&inbox->mailbox, &head)) {
	case SMLM_MAILBOX_EMPTY:
		break;
	case SMLM_MAILBOX_MESSAGE:
		*bytes = head.record.bytes;
		return (true);
	case SMLM_MAILBOX_MARKER:
		if (!smlm_registrations_firing(&inbox->registrations,
		    head.slot, &firing))
			break;
		*bytes = firing.record.bytes;
		return (true);
	}
	return (false);
}

smlm_receipt_t
smlm_peers_receive(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, smlm_receive_space_t space, uint32_t descriptor,
    uint32_t *to)
{
	smlm_inbox_t *inbox = peers == NULL ? NULL :
	    inbox_of(&peers->slots[slot], descriptor);
	smlm_message_figures_t figures;
	smlm_mailbox_head_t head;
	smlm_firing_t firing;
	bool fired = false;

	if (inbox == NULL || !smlm_code_message(smlm_objects_code(objects),
	    descriptor, &figures))
		return (SMLM_RECEIPT_BAD_MESSAGE);
	switch (smlm_mailbox_head(&inbox->mailbox, &head)) {
	case SMLM_MAILBOX_EMPTY:
		return (SMLM_RECEIPT_WAITING);
	case SMLM_MAILBOX_MESSAGE:
		break;
	case SMLM_MAILBOX_MARKER:
		/* Not reached: no step cancels, so every marker is live. */
		if (!smlm_registrations_firing(&inbox->registrations,
		    head.slot, &firing))
			__builtin_trap();
		head.record = firing.record;
		fired = true;
		break;
	}
	if (figures.words > 0 && smlm_build_open(objects))
		return (SMLM_RECEIPT_BUILD_OPEN);
	/* The room of the scratch does not show whether a region is open. */
	if (space == SMLM_RECEIVE_NO_REGION)
		return (SMLM_RECEIPT_NO_ROOM);
	switch (smlm_message_decode(objects, space == SMLM_RECEIVE_HEAP ?
	    SMLM_SPACE_HEAP : SMLM_SPACE_SCRATCH, descriptor, &head.record,
	    to)) {
	case SMLM_DECODED:
		break;
	case SMLM_DECODING_BUSY:
		return (SMLM_RECEIPT_BUILD_OPEN);
	case SMLM_DECODING_NO_ROOM:
		return (SMLM_RECEIPT_NO_ROOM);
	case SMLM_DECODING_BAD_RECORD:
		/*
		 * Not reached: the walk of a send sized each.  The fault ends
		 * the process, whose slots nothing may read any more.
		 */
		return (SMLM_RECEIPT_BAD_MESSAGE);
	}
#ifdef SMLM_PEERS_SEED_ORIGIN_OVER_MESSAGE
	/* Seeded fault: the origin starts at the message's last slot. */
	figures.slots--;
#endif
	if (fired) {
		to[figures.slots] = SMLM_ISA_ORIGIN_KIND_TIMER;
		to[figures.slots + 1] = firing.token;
		to[figures.slots + 2] = firing.missed;
		smlm_registrations_take(&inbox->registrations, &inbox->mailbox,
		    head.slot);
		return (SMLM_RECEIPT_TAKEN);
	}
	/* The origin of a message of the app's own: the app, and no route. */
	to[figures.slots] = SMLM_ISA_ORIGIN_KIND_PEER;
	to[figures.slots + 1] = head.sender;
	to[figures.slots + 2] = 0;
	smlm_mailbox_remove(&inbox->mailbox);
	return (SMLM_RECEIPT_TAKEN);
}

smlm_receipt_t
smlm_peers_receive_by(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t descriptor, uint32_t *at)
{
	const uint64_t deadline = at[0] | (uint64_t)at[1] << 32;
	smlm_message_figures_t figures;
	smlm_receipt_t receipt;

	receipt = smlm_peers_receive(peers, slot, objects, SMLM_RECEIVE_HEAP,
	    descriptor, &at[1]);
	if (receipt == SMLM_RECEIPT_TAKEN) {
		at[0] = 1;
#ifndef SMLM_PEERS_SEED_TAKEN_STAYS_ARMED
		/* Seeded fault: without this, a later wait is woken by this one's. */
		smlm_peers_remove_deadline(peers, slot);
#endif
		return (receipt);
	}
	if (receipt != SMLM_RECEIPT_WAITING)
		return (receipt);
#ifndef SMLM_PEERS_SEED_ARMED_WHEN_PAST
	if (*peers->clock < deadline) {
#else
	/* Seeded fault: a receive waits at its deadline too. */
	if (*peers->clock <= deadline) {
#endif
		smlm_peers_arm_deadline(peers, slot, deadline);
		return (receipt);
	}
	/* Not reached: the receive found the descriptor. */
	if (!smlm_code_message(smlm_objects_code(objects), descriptor,
	    &figures))
		__builtin_trap();
	__builtin_memset(at, 0, (1 + figures.slots + SMLM_ISA_ORIGIN_WORDS) *
	    sizeof(at[0]));
#ifdef SMLM_PEERS_SEED_OUTCOME_UNWRITTEN
	/* Seeded fault: the outcome's slot keeps the deadline's low word. */
	at[0] = (uint32_t)deadline;
#endif
	smlm_peers_remove_deadline(peers, slot);
	return (SMLM_RECEIPT_TIMED_OUT);
}

uint64_t
smlm_peers_instant(const smlm_peers_t *peers, uint64_t us)
{
	return (peers != NULL ? smlm_instant(*peers->clock,
	    smlm_ticks(us, peers->tick_hz)) : 0);
}

/*
 * The mailbox of the process in s, or NULL where it has none or its records do
 * not follow descriptor, a number of the app's own image.
 */
static smlm_inbox_t *
inbox_of(const smlm_process_slot_t *s, uint32_t descriptor)
{
#ifndef SMLM_PEERS_SEED_ANY_DESCRIPTOR
	return (s->inbox != NULL && s->inbox->descriptor == descriptor ?
	    s->inbox : NULL);
#else
	/* Seeded fault: a value is walked by a table not the mailbox's. */
	(void)descriptor;
	return (s->inbox);
#endif
}

void
smlm_peers_set_timer(const smlm_peers_t *peers, uint32_t number, uint64_t due)
{
	if (!smlm_timers_set(peers->timers, peers->app, number, due))
		return;
#ifndef SMLM_PEERS_SEED_SOURCE_STAYS
	/* Seeded fault: without this, the source keeps its turn. */
	if (smlm_timers_earliest(peers->timers) > *peers->clock)
		(void)smlm_sched_rest_source(peers->sched, peers->timer_source);
#endif
}

void
smlm_peers_arm_deadline(const smlm_peers_t *peers, uint32_t slot, uint64_t due)
{
	/*
	 * A due time that has come would go ahead of other apps' entries again
	 * and again; the step that arms has compared it with the clock.
	 */
#ifndef SMLM_PEERS_SEED_ARMED_WHEN_PAST
	if (due <= *peers->clock)
		__builtin_trap();
#endif
	smlm_peers_set_timer(peers, peers->slots[slot].timers_end - 1,
	    due < SMLM_CLOCK_END ? due : SMLM_CLOCK_END);
}

void
smlm_peers_remove_deadline(const smlm_peers_t *peers, uint32_t slot)
{
	smlm_peers_set_timer(peers, peers->slots[slot].timers_end - 1,
	    SMLM_DUE_NEVER);
}

uint32_t
smlm_peers_timer_slot(const smlm_peers_t *peers, uint32_t count, uint32_t number)
{
	uint32_t low = 0, high = count, middle;

	/* The first slot whose entries end past number. */
	while (low < high) {
#ifdef SMLM_TIMERS_COUNTED
		smlm_timers_work.probes++;
#endif
		middle = low + (high - low) / 2;
		if (peers->slots[middle].timers_end > number)
			high = middle;
		else
			low = middle + 1;
	}
	return (low);
}
