/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Messages between the processes of an app, and the timers and reply targets of
 * each: peers.h.
 */

#include <stdbool.h>
#include <stdckdint.h>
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
#include "smlm_sched.h"
#include "ticks.h"
#include "walk_units.h"

static_assert(SMLM_ISA_ORIGIN_WORDS == 3, "the origin is three words");

#ifdef SMLM_PEERS_SEED_ROOM_RESERVED
enum { RESERVED = 4 };	/* words */
#endif

/* The records of a ring that a unit of a cleanup takes out. */
#if defined(SMLM_PEERS_SEED_RING_STAYS)
/* Seeded fault: none, and the messages stay for the next process. */
#define	RECORDS_OF_A_UNIT	0u
#elif defined(SMLM_PEERS_SEED_RING_AT_ONCE)
/* Seeded fault: one unit empties the ring, however long. */
#define	RECORDS_OF_A_UNIT	UINT32_MAX
#else
#define	RECORDS_OF_A_UNIT	((uint32_t)SMLM_SCHED_CLEANUP_RECORDS)
#endif
#define	CLEARING_WORDS		((uint32_t)SMLM_SCHED_CLEARING_WORDS)

static smlm_inbox_t	*inbox_of(const smlm_process_slot_t *s,
    uint32_t descriptor);
static smlm_enrollment_t	enroll(const smlm_peers_t *peers,
    const smlm_process_slot_t *s, const uint8_t *record, uint32_t bytes,
    uint32_t *at);
static smlm_enrollment_t	enroll_step(const smlm_peers_t *peers,
    uint32_t slot, smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, const smlm_held_t *device, uint32_t *at);
static smlm_enrollment_t	enroll_watch(const smlm_peers_t *peers,
    const smlm_process_slot_t *s, const smlm_held_t *device,
    const uint8_t *record, uint32_t bytes, uint32_t *at);
static void	rest_watches(const smlm_peers_t *peers);
static void	unlink_source(const smlm_peers_t *peers,
    const smlm_process_slot_t *s, uint32_t registration);
static uint32_t	owner_of(const smlm_peers_t *peers, uint32_t word,
    uint32_t *registration);
static bool	answer(const smlm_peers_t *peers, const uint32_t *at,
    const uint8_t *record, uint32_t bytes);
static void	write_origin(const smlm_firing_t *firing, uint32_t *to);
static uint32_t	first_timer(const smlm_process_slot_t *s);
static void	wait_to_restart(const smlm_peers_t *peers, uint32_t slot);
static void	end_wait(const smlm_peers_t *peers, uint32_t slot);
static uint64_t	fire_timer(const smlm_peers_t *peers, smlm_inbox_t *inbox,
    uint32_t registration, uint64_t due);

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
 * A step of the walk that packs the message at message into record, pending at
 * place or, where that is NULL, not begun, with its place in walk after it.
 * SMLM_PACKED with the record's bytes in *bytes once the step can also pay for
 * the commit; until then a finished record goes on as an unfinished one does.
 */
static smlm_packing_t
pack_step(const smlm_objects_t *objects, uint32_t descriptor,
    const uint32_t *message, uint8_t *record, const smlm_message_place_t *place,
    smlm_message_walk_t *walk, uint32_t *bytes)
{
	smlm_packing_t packing;

	walk->units = SMLM_ISA_WALK_UNITS;
	/* What is sent stays in the app, so the one limit is the app's. */
	packing = place != NULL ?
	    smlm_message_pack_next(walk, objects, descriptor, place) :
	    smlm_message_pack_first(walk, objects, descriptor, message,
	    SMLM_IMAGE_GREATEST_MESSAGE_LIMIT, record);
	if (packing != SMLM_PACKED)
		return (packing);
	*bytes = (uint32_t)(walk->place.to - record);
	return (walk->units < commit_units(*bytes) ? SMLM_PACKING_GOES_ON :
	    SMLM_PACKED);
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
	switch (pack_step(objects, descriptor, message, record, place, &walk,
	    &bytes)) {
	case SMLM_PACKED:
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
    uint32_t descriptor)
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
		return (true);
	case SMLM_MAILBOX_MARKER:
		return (smlm_registrations_firing(&inbox->registrations,
		    head.slot, &firing));
	}
	return (false);
}

/*
 * A step of the decode of record by the receive of owner, pending at place or,
 * where that is NULL, not begun, into slots; TAKEN once its objects exist.
 */
static smlm_receipt_t
decode_step(smlm_objects_t *objects, smlm_owner_t owner,
    const smlm_decode_place_t *place, smlm_receive_space_t space,
    uint32_t descriptor, const smlm_record_t *record, uint32_t *slots)
{
	const smlm_space_kind_t into = space == SMLM_RECEIVE_HEAP ?
	    SMLM_SPACE_HEAP : SMLM_SPACE_SCRATCH;
	smlm_receipt_t receipt = SMLM_RECEIPT_BAD_MESSAGE;
	smlm_decode_walk_t walk;

	walk.units = SMLM_ISA_WALK_UNITS;
	switch (place != NULL ?
	    smlm_message_decode_next(&walk, objects, into, descriptor, record,
	    place) :
	    smlm_message_decode_first(&walk, objects, into, descriptor, record,
	    slots)) {
	case SMLM_DECODED:
		receipt = SMLM_RECEIPT_TAKEN;
		break;
	case SMLM_DECODING_GOES_ON:
		smlm_decode_walk_keep(objects, owner, &walk.place);
		return (SMLM_RECEIPT_GOES_ON);
	case SMLM_DECODING_BUSY:
		receipt = SMLM_RECEIPT_BUILD_OPEN;
		break;
	case SMLM_DECODING_NO_ROOM:
		receipt = SMLM_RECEIPT_NO_ROOM;
		break;
	case SMLM_DECODING_BAD_RECORD:
		/*
		 * Not reached: the walk of a send sized each.  The fault ends
		 * the process, whose slots nothing may read any more.
		 */
		break;
	}
	if (place != NULL)
		smlm_message_walk_end(objects);
	return (receipt);
}

/*
 * The seeded faults of a receive of several steps:
 * SMLM_PEERS_SEED_REMOVED_FIRST takes the record out of the ring in the first,
 * and SMLM_PEERS_SEED_TAKES_ONE_FIRING hands over the first firing alone.
 */
smlm_receipt_t
smlm_peers_receive(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, smlm_receive_space_t space,
    uint32_t descriptor, uint32_t *to)
{
	const smlm_owner_t owner = { .kind = SMLM_PENDING_RECEIVE, .pc = pc };
	smlm_inbox_t *inbox = peers == NULL ? NULL :
	    inbox_of(&peers->slots[slot], descriptor);
	const smlm_decode_place_t *place;
	smlm_message_figures_t figures;
	smlm_mailbox_head_t head;
	smlm_firing_t firing;
	smlm_receipt_t receipt;
	bool fired = false;

	if (inbox == NULL || !smlm_code_message(smlm_objects_code(objects),
	    descriptor, &figures))
		return (SMLM_RECEIPT_BAD_MESSAGE);
	/* One that a receive has begun to decode stays at the head. */
	switch (smlm_mailbox_head(&inbox->mailbox, &head)) {
	case SMLM_MAILBOX_EMPTY:
		return (SMLM_RECEIPT_WAITING);
	case SMLM_MAILBOX_MESSAGE:
		break;
	case SMLM_MAILBOX_MARKER:
		if (!smlm_registrations_firing(&inbox->registrations,
		    head.slot, &firing)) {
#ifdef SMLM_PEERS_SEED_DEAD_WAITS
			/* Seeded fault: what stands behind it is not looked at. */
			return (SMLM_RECEIPT_WAITING);
#endif
			smlm_registrations_take(&inbox->registrations,
			    &inbox->mailbox, head.slot);
			return (SMLM_RECEIPT_REMOVED);
		}
		head.record = firing.record;
		fired = true;
		break;
	}
	if (figures.words > 0 && smlm_build_open(objects))
		return (SMLM_RECEIPT_BUILD_OPEN);
	/* The room of the scratch does not show whether a region is open. */
	if (space == SMLM_RECEIVE_NO_REGION)
		return (SMLM_RECEIPT_NO_ROOM);
	place = smlm_decode_walk_place(objects, owner);
	receipt = decode_step(objects, owner, place, space, descriptor,
	    &head.record, to);
#ifdef SMLM_PEERS_SEED_REMOVED_FIRST
	if (receipt == SMLM_RECEIPT_GOES_ON && place == NULL && !fired)
		smlm_mailbox_remove(&inbox->mailbox);
#endif
	if (receipt != SMLM_RECEIPT_TAKEN)
		return (receipt);
#ifdef SMLM_PEERS_SEED_ORIGIN_OVER_MESSAGE
	/* Seeded fault: the origin starts at the message's last slot. */
	figures.slots--;
#endif
#ifdef SMLM_PEERS_SEED_TAKES_ONE_FIRING
	if (place != NULL)
		firing.missed = 0;
#endif
	if (fired) {
		write_origin(&firing, &to[figures.slots]);
		smlm_registrations_take(&inbox->registrations, &inbox->mailbox,
		    head.slot);
		return (SMLM_RECEIPT_TAKEN);
	}
	/* The origin of a message of the app's own: the app, and no route. */
	to[figures.slots] = SMLM_ISA_ORIGIN_KIND_PEER;
	to[figures.slots + 1] = head.sender;
#ifdef SMLM_PEERS_SEED_NO_SENDER
	/* Seeded fault: every message says that the first app sent it. */
	to[figures.slots + 1] = 0;
#endif
	to[figures.slots + 2] = 0;
	smlm_mailbox_remove(&inbox->mailbox);
	return (SMLM_RECEIPT_TAKEN);
}

/* Writes the origin of what a registration delivers to the three words at to. */
static void
write_origin(const smlm_firing_t *firing, uint32_t *to)
{
	if (firing->reply) {
		to[0] = SMLM_ISA_ORIGIN_KIND_REPLY;
		to[1] = firing->token;
		to[2] = 0;
		return;
	}
	if (firing->watch) {
		to[0] = SMLM_ISA_ORIGIN_KIND_DEVICE;
		to[1] = firing->token;
		to[2] = 0;
		return;
	}
	to[0] = SMLM_ISA_ORIGIN_KIND_TIMER;
#ifndef SMLM_PEERS_SEED_ORIGIN_PARTS_EXCHANGED
	to[1] = firing->missed;
	to[2] = firing->token;
#else
	to[1] = firing->token;
	to[2] = firing->missed;
#endif
}

smlm_receipt_t
smlm_peers_receive_by(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor, uint32_t *at)
{
	smlm_message_figures_t figures;
	smlm_receipt_t receipt;
	uint64_t deadline;
	uint32_t token;

	receipt = smlm_peers_receive(peers, slot, objects, pc,
	    SMLM_RECEIVE_HEAP, descriptor, &at[1]);
	if (receipt == SMLM_RECEIPT_TAKEN)
		at[0] = 1;
#ifndef SMLM_PEERS_SEED_TAKEN_STAYS_ARMED
	/*
	 * A record ends the wait, whenever it is whole.  Seeded fault: without
	 * this, a later wait is woken by this one's deadline.
	 */
	if (receipt == SMLM_RECEIPT_TAKEN || receipt == SMLM_RECEIPT_GOES_ON)
		smlm_peers_remove_deadline(peers, slot);
#endif
	if (receipt != SMLM_RECEIPT_WAITING)
		return (receipt);
	/* Nothing is written yet, so the deadline is still there. */
	deadline = at[0] | (uint64_t)at[1] << 32;
#ifndef SMLM_PEERS_SEED_ARMED_WHEN_PAST
	if (*peers->clock < deadline) {
#else
	/* Seeded fault: a receive waits at its deadline too. */
	if (*peers->clock <= deadline) {
#endif
		smlm_peers_arm_deadline(peers, slot, deadline);
		return (receipt);
	}
	token = at[2];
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
#ifndef SMLM_PEERS_SEED_TIMEOUT_LEAVES_TARGET
	/* Seeded fault: without this, a reply after the timeout is accepted. */
	smlm_registrations_close(&peers->slots[slot].inbox->registrations,
	    token);
#else
	(void)token;
#endif
	return (SMLM_RECEIPT_TIMED_OUT);
}

smlm_enrollment_t
smlm_peers_timer(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at)
{
	return (enroll_step(peers, slot, objects, pc, descriptor, message, NULL,
	    at));
}

smlm_enrollment_t
smlm_peers_watch(const smlm_peers_t *peers, uint32_t slot,
    smlm_objects_t *objects, uint32_t pc, uint32_t descriptor,
    const uint32_t *message, uint32_t *at)
{
	const smlm_held_t *device = smlm_peer_device(peers, slot, at[0]);

#ifdef SMLM_PEERS_SEED_WATCH_IN_TABLE
	/* Seeded fault: the word is looked up in the engine's record. */
	if (at[0] < peers->watches->bound->count)
		device = &peers->watches->bound->rows[at[0]];
#endif
	if (device == NULL)
		return (SMLM_ENROLLING_NO_DEVICE);
	return (enroll_step(peers, slot, objects, pc, descriptor, message, device,
	    at));
}

/*
 * A step of the walk of a registration's message, whose last one registers: a
 * timer, or the watch of device where that is not NULL.
 */
static smlm_enrollment_t
enroll_step(const smlm_peers_t *peers, uint32_t slot, smlm_objects_t *objects,
    uint32_t pc, uint32_t descriptor, const uint32_t *message,
    const smlm_held_t *device, uint32_t *at)
{
	const smlm_owner_t owner = { .kind = SMLM_PENDING_MESSAGE, .pc = pc };
	const smlm_process_slot_t *s = peers == NULL ? NULL :
	    &peers->slots[slot];
	const smlm_message_place_t *place;
	smlm_enrollment_t how = SMLM_ENROLLING_BAD_MESSAGE;
	smlm_message_walk_t walk;
	uint8_t *record;
	uint32_t bytes;

	/* The descriptor of a walk that is under way has passed. */
	if (s == NULL || inbox_of(s, descriptor) == NULL)
		return (how);
	record = smlm_objects_packing_room(objects, owner, &place);
	/* Not reached: no registration begins while an operation is pending. */
	if (record == NULL)
		__builtin_trap();
	switch (pack_step(objects, descriptor, message, record, place, &walk,
	    &bytes)) {
	case SMLM_PACKED:
		how = device == NULL ? enroll(peers, s, record, bytes, at) :
		    enroll_watch(peers, s, device, record, bytes, at);
		break;
	case SMLM_PACKING_GOES_ON:
		smlm_message_walk_keep(objects, owner, &walk.place);
		return (SMLM_ENROLLING_GOES_ON);
	case SMLM_PACKING_BAD_MESSAGE:
		break;
	case SMLM_PACKING_TOO_LARGE:
		how = SMLM_ENROLLING_QUOTA;
		break;
	}
	if (place != NULL)
		smlm_message_walk_end(objects);
	return (how);
}

/*
 * Registers a timer of the process in s with the finished record, whose
 * duration and repetition are at at, where its token goes; or finds no slot.
 */
static smlm_enrollment_t
enroll(const smlm_peers_t *peers, const smlm_process_slot_t *s,
    const uint8_t *record, uint32_t bytes, uint32_t *at)
{
	smlm_registrations_t *r = &s->inbox->registrations;
	uint8_t *to = smlm_registrations_offer(r, bytes);
	uint64_t ticks;
	uint32_t registration;

	if (to == NULL)
		return (SMLM_ENROLLING_QUOTA);
	__builtin_memcpy(to, record, bytes);
	ticks = smlm_ticks(at[0] | (uint64_t)at[1] << 32, peers->tick_hz);
	/* A due time is later than the clock, so only an observation meets it. */
	if (ticks == 0)
		ticks = 1;
	registration = smlm_registrations_open(r, bytes, at[2] != 0 ? ticks : 0);
	smlm_peers_set_timer(peers, first_timer(s) + registration,
	    smlm_instant(*peers->clock, ticks));
	at[0] = smlm_registrations_token(r, registration);
	return (SMLM_ENROLLED);
}

/*
 * Sets the watch of device, one of the process in s, with the finished record,
 * and fires it, since what the device had to tell may have come before; at at
 * goes its token.  Or finds no slot.
 */
static smlm_enrollment_t
enroll_watch(const smlm_peers_t *peers, const smlm_process_slot_t *s,
    const smlm_held_t *device, const uint8_t *record, uint32_t bytes,
    uint32_t *at)
{
	smlm_registrations_t *r = &s->inbox->registrations;
	const uint32_t registration = smlm_registrations_watch(r,
	    device->watch != 0 ? device->watch - 1u : SMLM_REGISTRATION_NONE,
	    (uint32_t)(device - s->held), record, bytes);

	if (registration == SMLM_REGISTRATION_NONE)
		return (SMLM_ENROLLING_QUOTA);
	smlm_watches_set(peers->watches, device, registration);
	rest_watches(peers);
#ifndef SMLM_PEERS_SEED_WATCH_OWES_NOTHING
	/* Seeded fault: without this, what came before the watch is missed. */
	(void)smlm_registrations_fire(r, &s->inbox->mailbox, registration, 1,
	    *peers->clock);
#endif
	at[0] = smlm_registrations_token(r, registration);
	return (SMLM_ENROLLED);
}

void
smlm_peers_lent(const smlm_peers_t *peers, const smlm_held_t *device,
    smlm_lent_t lent)
{
	smlm_held_t *rows = peers->watches->bound->rows;

#ifdef SMLM_PEERS_SEED_LENT_COPIED
	/* Seeded fault: the engine copies short loans, which nothing reads. */
	if (lent.bytes != NULL && lent.length <= sizeof(rows->copy))
		__builtin_memcpy(rows[device - rows].copy, lent.bytes,
		    lent.length);
#endif
	rows[device - rows].lent = lent;
}

/* Leaves the source of the devices' signals ready only while one is owed. */
static void
rest_watches(const smlm_peers_t *peers)
{
#ifdef SMLM_PEERS_SEED_WATCHES_STAY_READY
	/* Seeded fault: the source keeps its turn with nothing to deliver. */
	return;
#endif
	if (peers->watches->count == 0)
		(void)smlm_sched_rest_source(peers->sched,
		    peers->watches->source);
}

/*
 * Takes out what fires slot registration of the process in s, whose
 * registration has ended: its due time, or the watch of its device.
 */
static void
unlink_source(const smlm_peers_t *peers, const smlm_process_slot_t *s,
    uint32_t registration)
{
	const uint32_t device = smlm_registrations_watched(
	    &s->inbox->registrations, registration);

	smlm_peers_set_timer(peers, first_timer(s) + registration,
	    SMLM_DUE_NEVER);
	if (device == SMLM_REGISTRATION_NONE)
		return;
#ifdef SMLM_PEERS_SEED_WATCH_STAYS
	/* Seeded fault: a signal fires what the slot holds next. */
	return;
#endif
	smlm_watches_end(peers->watches, &s->held[device], registration);
	rest_watches(peers);
}

void
smlm_peers_serve_watch(const smlm_peers_t *peers, const smlm_held_t *held)
{
	const smlm_process_slot_t *s = smlm_peer_live(peers, held->process);

	if (s == NULL)
		return;
	/* Not reached: the end of a registration takes its watch out. */
	if (!smlm_registrations_fire(&s->inbox->registrations,
	    &s->inbox->mailbox, held->watch - 1u, 1, *peers->clock))
		__builtin_trap();
	(void)smlm_sched_wake(peers->sched, peers->app, held->process);
}

void
smlm_peers_cancel(const smlm_peers_t *peers, uint32_t slot, uint32_t token)
{
	smlm_process_slot_t *s = peers == NULL ? NULL : &peers->slots[slot];
	uint32_t registration;

	if (s == NULL || s->inbox == NULL)
		return;
	registration = smlm_registrations_cancel(&s->inbox->registrations, token);
	if (registration == SMLM_REGISTRATION_NONE)
		return;
#ifndef SMLM_PEERS_SEED_CANCELED_STAYS_ARMED
	/* Seeded fault: without this, the slot's next registration fires early. */
	unlink_source(peers, s, registration);
#endif
}

bool
smlm_peers_clean(const smlm_peers_t *peers, uint32_t slot,
    const smlm_code_t *code)
{
	smlm_process_slot_t *s = &peers->slots[slot];
	uint32_t registration, discarded = 0;

	switch (s->cleanup) {
	case 0:
		__builtin_trap();
	case SMLM_CLEANUP_MEMORY:
#ifndef SMLM_PEERS_SEED_HEAP_STAYS
		/* Seeded fault: without this, the next process has less heap. */
		smlm_objects_reset(s->objects, code);
#else
		(void)code;
#endif
		s->cleanup = 0;
		wait_to_restart(peers, slot);
		return (false);
	case SMLM_CLEANUP_RING:
		discarded = smlm_mailbox_discard(&s->inbox->mailbox,
		    RECORDS_OF_A_UNIT);
#ifndef SMLM_PEERS_SEED_RING_STAYS
		if (smlm_mailbox_empty(&s->inbox->mailbox))
#endif
			s->cleanup = SMLM_CLEANUP_MEMORY;
		break;
	default:
		s->cleanup--;
		registration = s->cleanup - SMLM_CLEANUP_RING;
#ifndef SMLM_PEERS_SEED_REGISTRATIONS_STAY
		/* Seeded fault: without this, a registration outlives it. */
		discarded = smlm_registrations_clear(&s->inbox->registrations,
		    registration);
#endif
#ifndef SMLM_PEERS_SEED_TIMERS_STAY
		/* Seeded fault: without this, the next process has its timer. */
		unlink_source(peers, s, registration);
#endif
		break;
	}
#ifndef SMLM_PEERS_SEED_DISCARDS_UNCOUNTED
	/* Seeded fault: without this, nobody learns what was lost. */
	if (ckd_add(&s->discarded, s->discarded, discarded))
		s->discarded = UINT32_MAX;
#else
	(void)discarded;
#endif
	return (true);
}

/* What the end of a cleanup makes of the restart that the end decided, if any. */
static void
wait_to_restart(const smlm_peers_t *peers, uint32_t slot)
{
	const smlm_process_slot_t *s = &peers->slots[slot];
	smlm_restarts_t *r = s->restarts;
	uint32_t entry;

	if (!smlm_restarts_pending(r))
		return;
	if (peers->halted) {
		r->state = SMLM_RESTART_NONE;
		return;
	}
	r->state = SMLM_RESTART_WAITING;
#ifndef SMLM_PEERS_SEED_RESTART_IN_WAIT
	entry = smlm_slot_restart_entry(s);
#else
	/* Seeded fault: the restart takes the entry of its process's waits. */
	entry = smlm_slot_wait_entry(s);
#endif
	smlm_peers_set_timer(peers, entry, smlm_instant(*peers->clock, r->wait));
}

void
smlm_peers_cancel_restart(const smlm_peers_t *peers, uint32_t slot)
{
	const smlm_process_slot_t *s = &peers->slots[slot];

	if (s->restarts == NULL || s->restarts->state != SMLM_RESTART_WAITING)
		return;
	s->restarts->state = SMLM_RESTART_NONE;
#ifndef SMLM_PEERS_SEED_WAIT_STAYS
	/* Seeded fault: without this, the host is woken for nothing. */
	smlm_peers_set_timer(peers, smlm_slot_restart_entry(s),
	    SMLM_DUE_NEVER);
#endif
}

void
smlm_peers_begin(const smlm_peers_t *peers, uint32_t slot)
{
	smlm_process_slot_t *s = &peers->slots[slot];

	if (s->home == NULL || !smlm_process_slot_can_begin(s))
		__builtin_trap();
	smlm_process_again(s->home);
	s->process = s->home;
	/* A stack has fewer than 2^29 words. */
	s->starting = SMLM_STARTING_CLEARED +
	    (smlm_process_stack_words(s->home) + CLEARING_WORDS - 1) /
	    CLEARING_WORDS;
#ifdef SMLM_PEERS_SEED_STACK_STAYS
	/* Seeded fault: a process finds what its predecessor computed. */
	s->starting = SMLM_STARTING_CLEARED;
#endif
#ifdef SMLM_PEERS_SEED_SERIAL_AFRESH
	/* Seeded fault: a kept address names a target of the next process. */
	s->serial = 0;
#endif
	(void)smlm_sched_wake(peers->sched, peers->app, slot);
}

bool
smlm_peers_clear(smlm_process_slot_t *s)
{
	const uint32_t words = smlm_process_stack_words(s->process);
	uint32_t from, to;

	/* The units that are left clear the words below these. */
	s->starting--;
	from = (s->starting - SMLM_STARTING_CLEARED) * CLEARING_WORDS;
	to = words - from < CLEARING_WORDS ? words : from + CLEARING_WORDS;
	smlm_process_clear_stack(s->process, from, to);
	return (s->starting > SMLM_STARTING_CLEARED);
}

bool
smlm_peers_expect(const smlm_peers_t *peers, uint32_t slot, uint32_t *to)
{
	smlm_process_slot_t *s = peers == NULL ? NULL : &peers->slots[slot];
	smlm_registrations_t *r;
	uint32_t registration;

	if (s == NULL || s->inbox == NULL)
		return (false);
#ifndef SMLM_PEERS_SEED_SERIAL_WRAPS
	/* Seeded fault: without this, a kept address names a later target. */
	if (s->serial == SMLM_LAST_SERIAL)
		return (false);
#endif
	r = &s->inbox->registrations;
	registration = smlm_registrations_expect(r, s->serial + 1);
	if (registration == SMLM_REGISTRATION_NONE)
		return (false);
	s->serial++;
	/* Admission holds the numbers of all pairs to a word. */
	to[0] = slot * peers->registrations + registration;
	to[1] = (uint32_t)s->serial;
	to[2] = (uint32_t)(s->serial >> 32);
	to[3] = smlm_registrations_token(r, registration);
	return (true);
}

smlm_sending_t
smlm_peers_reply(const smlm_peers_t *peers, smlm_objects_t *objects,
    uint32_t pc, uint32_t descriptor, const uint32_t *message, uint32_t *at)
{
	const smlm_owner_t owner = { .kind = SMLM_PENDING_MESSAGE, .pc = pc };
	const smlm_message_place_t *place;
	smlm_sending_t how = SMLM_SENDING_BAD_MESSAGE;
	smlm_message_walk_t walk;
	uint8_t *record;
	uint32_t bytes, slot, registration;

	if (peers == NULL)
		return (how);
	slot = owner_of(peers, at[0], &registration);
	/* Of a walk that is under way both have passed, and neither changes. */
	if (slot >= peers->slot_count ||
	    inbox_of(&peers->slots[slot], descriptor) == NULL)
		return (how);
#ifdef SMLM_PEERS_SEED_CLOSED_FIRST
	/* Seeded fault: the target decides before the walk. */
	if (peers->slots[slot].process == NULL) {
		*at = SMLM_ISA_SEND_OUTCOME_CLOSED;
		return (SMLM_SENDING_DONE);
	}
#endif
	record = smlm_objects_packing_room(objects, owner, &place);
	/* Not reached: no reply begins while an operation is pending. */
	if (record == NULL)
		__builtin_trap();
	switch (pack_step(objects, descriptor, message, record, place, &walk,
	    &bytes)) {
	case SMLM_PACKED:
		*at = answer(peers, at, record, bytes) ?
		    SMLM_ISA_SEND_OUTCOME_SENT : SMLM_ISA_SEND_OUTCOME_CLOSED;
		how = SMLM_SENDING_DONE;
		break;
	case SMLM_PACKING_GOES_ON:
		smlm_message_walk_keep(objects, owner, &walk.place);
		return (SMLM_SENDING_GOES_ON);
	case SMLM_PACKING_BAD_MESSAGE:
		break;
	case SMLM_PACKING_TOO_LARGE:
		*at = SMLM_ISA_SEND_OUTCOME_TOO_LARGE;
		how = SMLM_SENDING_DONE;
		break;
	}
	return (send_ends(objects, place, how));
}

/*
 * The process slot that the word of an address names, any word, with the number
 * of its registration slot in *registration.
 */
static uint32_t
owner_of(const smlm_peers_t *peers, uint32_t word, uint32_t *registration)
{
	const uint32_t slot = word / peers->registrations;

	*registration = word - slot * peers->registrations;
	return (slot);
}

/*
 * Answers the target whose address is at at, of a process slot of the app, with
 * the finished record and wakes its owner; or finds that it does not wait.
 */
static bool
answer(const smlm_peers_t *peers, const uint32_t *at, const uint8_t *record,
    uint32_t bytes)
{
	uint32_t registration;
	const uint32_t slot = owner_of(peers, at[0], &registration);
	const smlm_process_slot_t *s = &peers->slots[slot];

#ifndef SMLM_PEERS_SEED_ENDED_ANSWERED
	/* Seeded fault: without this, a target answers until it is cleared. */
	if (smlm_peer_live(peers, slot) == NULL)
		return (false);
#endif
	if (!smlm_registrations_answer(&s->inbox->registrations,
	    &s->inbox->mailbox, registration, at[1] | (uint64_t)at[2] << 32,
	    record, bytes, *peers->clock))
		return (false);
#ifndef SMLM_PEERS_SEED_REPLY_WAKES_NOBODY
	/* Seeded fault: without this, a client sleeps through its answer. */
	(void)smlm_sched_wake(peers->sched, peers->app, slot);
#endif
	return (true);
}

void
smlm_peers_serve_timer(const smlm_peers_t *peers, uint32_t slot,
    uint32_t number)
{
	const smlm_process_slot_t *s = &peers->slots[slot];
	const uint64_t due = smlm_timers_due(peers->timers, peers->app, number);
	uint64_t next = SMLM_DUE_NEVER;

	if (s->restarts != NULL && number == smlm_slot_restart_entry(s)) {
		end_wait(peers, slot);
		return;
	}
	s = smlm_peer_live(peers, slot);
	if (s == NULL) {
#ifdef SMLM_PEERS_SEED_ENDED_REPEATS
		/* Seeded fault: the entry of an ended process comes due for ever. */
		next = *peers->clock + 1;
#endif
		smlm_peers_set_timer(peers, number, next);
		return;
	}
	if (number != smlm_slot_wait_entry(s))
		next = fire_timer(peers, s->inbox, number - first_timer(s), due);
	smlm_peers_set_timer(peers, number, next);
#ifdef SMLM_PEERS_SEED_FIRING_WAKES_NOBODY
	/* Seeded fault: a process that waits sleeps through its timer. */
	if (number != smlm_slot_wait_entry(s))
		return;
#endif
	(void)smlm_sched_wake(peers->sched, peers->app, slot);
}

/*
 * The wait of slot slot is over, whose entry is due: the process begins.  The
 * entry is there only while the slot waits, and a halt takes it out before the
 * source of timers has another turn.
 */
static void
end_wait(const smlm_peers_t *peers, uint32_t slot)
{
	const smlm_process_slot_t *s = &peers->slots[slot];
	smlm_restarts_t *r = s->restarts;

	smlm_peers_set_timer(peers, smlm_slot_restart_entry(s),
	    SMLM_DUE_NEVER);
	if (peers->halted || r->state != SMLM_RESTART_WAITING)
		__builtin_trap();
	r->state = SMLM_RESTART_NONE;
	if (r->begun < UINT32_MAX)
		r->begun++;
	smlm_peers_begin(peers, slot);
}

/*
 * Fires the timer in slot registration of the inbox, which was due at due, and
 * returns its next due time.
 */
static uint64_t
fire_timer(const smlm_peers_t *peers, smlm_inbox_t *inbox,
    uint32_t registration, uint64_t due)
{
	const uint64_t period = smlm_registrations_period(&inbox->registrations,
	    registration);
	smlm_late_t late = { .count = 1, .next = SMLM_DUE_NEVER };

	if (period != 0)
		late = smlm_late(*peers->clock, due, period);
	/* Not reached: the end of a registration takes its entry out. */
	if (!smlm_registrations_fire(&inbox->registrations, &inbox->mailbox,
	    registration, late.count, *peers->clock))
		__builtin_trap();
	return (late.next);
}

/*
 * The number of the first timer entry of the process in s, which has a mailbox:
 * that of its first registration slot, and with none that of its wait.
 */
static uint32_t
first_timer(const smlm_process_slot_t *s)
{
	return (smlm_slot_wait_entry(s) - s->inbox->registrations.count);
}

bool
smlm_peers_sleep(const smlm_peers_t *peers, uint32_t slot, uint64_t instant)
{
	uint64_t due = SMLM_CLOCK_END;
	bool over;

	if (peers == NULL)
		return (true);
#ifdef SMLM_PEERS_SEED_SLEEP_LOSES_MESSAGE
	/* Seeded fault: a message that finds its receiver asleep is lost. */
	if (peers->slots[slot].inbox != NULL)
		(void)smlm_mailbox_discard(&peers->slots[slot].inbox->mailbox,
		    1);
#endif
#ifdef SMLM_PEERS_SEED_MESSAGE_ENDS_SLEEP
	/* Seeded fault: an arrival ends a sleep as it ends a receive. */
	if (peers->slots[slot].inbox != NULL &&
	    !smlm_mailbox_empty(&peers->slots[slot].inbox->mailbox))
		return (true);
#endif
#ifndef SMLM_PEERS_SEED_SLEEP_ENDS_AT_INSTANT
	over = *peers->clock > instant;
#else
	/* Seeded fault: a sleep ends early by the part of a tick. */
	over = *peers->clock >= instant;
#endif
	if (over)
		due = SMLM_DUE_NEVER;
	else if (instant < SMLM_CLOCK_END)
		due = instant + 1;
	smlm_peers_set_timer(peers, smlm_slot_wait_entry(&peers->slots[slot]),
	    due);
	return (over);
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
	smlm_peers_set_timer(peers, smlm_slot_wait_entry(&peers->slots[slot]),
	    due < SMLM_CLOCK_END ? due : SMLM_CLOCK_END);
}

void
smlm_peers_remove_deadline(const smlm_peers_t *peers, uint32_t slot)
{
	smlm_peers_set_timer(peers, smlm_slot_wait_entry(&peers->slots[slot]),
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
